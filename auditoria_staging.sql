\encoding UTF8

\echo ''
\echo '=============================================================================='
\echo ' PAINEL RESUMO DA AUDITORIA (STAGING vs PRODUCAO)'
\echo ' Escalas calibradas: nota (0 a 100) | porc_faltas (0.0 a 100.0)'
\echo ' Legenda: [BLOQUEANTE] corrige antes de migrar | [REVISAR] conferir caso a caso'
\echo '=============================================================================='
\echo ''

WITH
cfg AS (
    SELECT
        E'[\r\n\t]| {2,}|' || chr(160) || '|' || chr(65533)
        || '|' || chr(195) || '[' || chr(160) || '-' || chr(191)
        || chr(8364) || chr(8218) || chr(402) || chr(8225) || chr(8240)
        || chr(352) || chr(338) || chr(381) || chr(8216) || chr(8217)
        || chr(8220) || chr(8221) || chr(8226) || chr(8211) || chr(8212)
        || chr(353) || chr(339) || chr(382) || chr(376) || ']'
        || '|' || chr(194) || '[' || chr(160) || '-' || chr(191) || ']' AS re_sujeira
),
c01_vazios AS (
    SELECT (
        SELECT COUNT(*) FROM public.staging_resultado
        WHERE ano IS NULL OR NULLIF(TRIM(turma), '') IS NULL
           OR NULLIF(TRIM(oc), '') IS NULL OR NULLIF(TRIM(estudante), '') IS NULL
    ) + (
        SELECT COUNT(*) FROM public.staging_notas
        WHERE ano IS NULL OR NULLIF(TRIM(turma), '') IS NULL
           OR NULLIF(TRIM(estudante), '') IS NULL OR NULLIF(TRIM(disciplina), '') IS NULL
    ) AS n
),
c02_dup_res AS (
    SELECT COUNT(*) AS n FROM (
        SELECT ano, TRIM(turma), TRIM(estudante)
        FROM public.staging_resultado
        GROUP BY ano, TRIM(turma), TRIM(estudante)
        HAVING COUNT(*) > 1
    ) t
),
c03_dup_not AS (
    SELECT COUNT(*) AS n FROM (
        SELECT ano, TRIM(turma), TRIM(estudante), TRIM(disciplina)
        FROM public.staging_notas
        GROUP BY ano, TRIM(turma), TRIM(estudante), TRIM(disciplina)
        HAVING COUNT(*) > 1
    ) t
),
c04_orfas AS (
    SELECT COUNT(*) AS n
    FROM public.staging_notas n
    LEFT JOIN public.staging_resultado r
      ON r.ano = n.ano AND TRIM(r.turma) = TRIM(n.turma) AND TRIM(r.estudante) = TRIM(n.estudante)
    WHERE r.estudante IS NULL
),
c05_sistec_bloq AS (
    SELECT (
        SELECT COUNT(*) FROM (
            SELECT TRIM(estudante) FROM public.staging_sistec
            WHERE NULLIF(TRIM(estudante), '') IS NOT NULL
            GROUP BY TRIM(estudante) HAVING COUNT(*) > 1
        ) a
    ) + (
        SELECT COUNT(*) FROM (
            SELECT NULLIF(TRIM(cd_sistec), '') FROM public.staging_sistec
            WHERE NULLIF(TRIM(cd_sistec), '') IS NOT NULL
            GROUP BY NULLIF(TRIM(cd_sistec), '') HAVING COUNT(*) > 1
        ) b
    ) + (
        SELECT COUNT(*) FROM public.staging_sistec s
        JOIN public.estudantes e ON e.cd_sistec = NULLIF(TRIM(s.cd_sistec), '')
        WHERE e.nome <> TRIM(s.estudante)
    ) AS n
),
c06_est_match AS (
    WITH prod_norm AS (
        SELECT nome, nome_norm,
               split_part(nome_norm, ' ', 1) AS p1,
               split_part(nome_norm, ' ', 2) AS p2,
               regexp_replace(nome_norm, '^.* ', '') AS ult
        FROM (
            SELECT nome,
                   translate(lower(regexp_replace(trim(nome), '\s+', ' ', 'g')),
                             'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc') AS nome_norm
            FROM public.estudantes
        ) x
    ),
    stg_novos AS (
        SELECT turma, estudante_staging, nome_norm,
               split_part(nome_norm, ' ', 1) AS p1,
               split_part(nome_norm, ' ', 2) AS p2,
               regexp_replace(nome_norm, '^.* ', '') AS ult
        FROM (
            SELECT DISTINCT TRIM(r.turma) AS turma, TRIM(r.estudante) AS estudante_staging,
                   translate(lower(regexp_replace(trim(r.estudante), '\s+', ' ', 'g')),
                             'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc') AS nome_norm
            FROM public.staging_resultado r
            WHERE NULLIF(TRIM(r.estudante), '') IS NOT NULL
              AND NOT EXISTS (SELECT 1 FROM public.estudantes e WHERE e.nome = TRIM(r.estudante))
        ) y
    )
    SELECT COUNT(DISTINCT s.estudante_staging) AS n
    FROM stg_novos s
    JOIN prod_norm p
      ON p.nome_norm = s.nome_norm
      OR (
          s.turma !~ '^1'
          AND s.p1 = p.p1
          AND (
              (s.ult <> s.p1 AND s.ult = p.ult)
              OR (s.p2 <> '' AND s.p2 = p.p2 AND s.p2 NOT IN ('da','de','do','das','dos','e'))
          )
      )
),
c07_vet_novos AS (
    SELECT COUNT(DISTINCT TRIM(r.estudante)) AS n
    FROM public.staging_resultado r
    WHERE TRIM(r.turma) !~ '^1'
      AND NULLIF(TRIM(r.estudante), '') IS NOT NULL
      AND NOT EXISTS (SELECT 1 FROM public.estudantes e WHERE e.nome = TRIM(r.estudante))
),
c08_ocs_parecidas AS (
    WITH stg_ocs AS (
        SELECT DISTINCT TRIM(oc) AS oc_stg,
               regexp_replace(lower(trim(oc)), '[^a-z0-9]', '', 'g') AS oc_norm
        FROM public.staging_resultado
        WHERE NULLIF(TRIM(oc), '') IS NOT NULL
    ),
    prod_ocs AS (
        SELECT codigo AS oc_prod,
               regexp_replace(lower(trim(codigo)), '[^a-z0-9]', '', 'g') AS oc_norm
        FROM public.ocs
    )
    SELECT (
        SELECT COUNT(*) FROM stg_ocs s
        JOIN prod_ocs p ON p.oc_norm = s.oc_norm AND p.oc_prod <> s.oc_stg
    ) + (
        SELECT COUNT(*) FROM stg_ocs s1
        JOIN stg_ocs s2 ON s1.oc_norm = s2.oc_norm AND s1.oc_stg < s2.oc_stg
    ) AS n
),
c09_disc_oc_antiga AS (
    SELECT COUNT(*) AS n FROM (
        SELECT DISTINCT o.id, TRIM(n.disciplina)
        FROM public.staging_notas n
        JOIN public.staging_resultado r
          ON r.ano = n.ano AND TRIM(r.turma) = TRIM(n.turma) AND TRIM(r.estudante) = TRIM(n.estudante)
        JOIN public.ocs o ON o.codigo = TRIM(r.oc)
        WHERE NOT EXISTS (
            SELECT 1 FROM public.disciplinas d WHERE d.oc_id = o.id AND d.nome = TRIM(n.disciplina)
        )
    ) t
),
c10_disc_grafia_stg AS (
    SELECT COUNT(*) AS n FROM (
        SELECT TRIM(r.oc),
               translate(lower(regexp_replace(trim(n.disciplina), '\s+', ' ', 'g')),
                         'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc') AS disc_norm
        FROM public.staging_notas n
        JOIN public.staging_resultado r
          ON r.ano = n.ano AND TRIM(r.turma) = TRIM(n.turma) AND TRIM(r.estudante) = TRIM(n.estudante)
        GROUP BY TRIM(r.oc),
                 translate(lower(regexp_replace(trim(n.disciplina), '\s+', ' ', 'g')),
                           'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc')
        HAVING COUNT(DISTINCT TRIM(n.disciplina)) > 1
    ) t
),
c11_sobreposicao AS (
    SELECT (
        SELECT COUNT(*)
        FROM public.staging_resultado r
        JOIN public.ocs o        ON o.codigo       = TRIM(r.oc)
        JOIN public.estudantes e ON e.nome         = TRIM(r.estudante)
        JOIN public.turmas t     ON t.ano          = r.ano
                                AND t.nome         = TRIM(r.turma)
                                AND t.oc_id        = o.id
        JOIN public.matriculas m ON m.estudante_id = e.id
                                AND m.turma_id     = t.id
    ) + (
        SELECT COUNT(*)
        FROM public.staging_notas n
        JOIN public.staging_resultado r
          ON r.ano = n.ano AND TRIM(r.turma) = TRIM(n.turma) AND TRIM(r.estudante) = TRIM(n.estudante)
        JOIN public.ocs o         ON o.codigo       = TRIM(r.oc)
        JOIN public.estudantes e  ON e.nome         = TRIM(n.estudante)
        JOIN public.turmas t      ON t.ano          = r.ano
                                 AND t.nome         = TRIM(r.turma)
                                 AND t.oc_id        = o.id
        JOIN public.matriculas m  ON m.estudante_id = e.id
                                 AND m.turma_id     = t.id
        JOIN public.disciplinas d ON d.nome         = TRIM(n.disciplina)
                                 AND d.oc_id        = t.oc_id
        JOIN public.notas nt      ON nt.matricula_id  = m.id
                                 AND nt.disciplina_id = d.id
    ) AS n
),
c12_anos AS (
    SELECT COUNT(DISTINCT ano) AS n FROM (
        SELECT ano FROM public.staging_resultado WHERE ano IS NOT NULL
        UNION
        SELECT ano FROM public.staging_notas WHERE ano IS NOT NULL
    ) a
),
c13_multi_turma AS (
    SELECT COUNT(*) AS n FROM (
        SELECT ano, TRIM(estudante)
        FROM public.staging_resultado
        GROUP BY ano, TRIM(estudante)
        HAVING COUNT(*) > 1
    ) t
),
c14_anom_notas AS (
    WITH c AS (
        SELECT r.ano, TRIM(r.turma) AS turma, TRIM(r.oc) AS oc, TRIM(r.estudante) AS estudante,
               COUNT(n.disciplina) AS qtd_notas
        FROM public.staging_resultado r
        LEFT JOIN public.staging_notas n
          ON n.ano = r.ano AND TRIM(n.turma) = TRIM(r.turma) AND TRIM(n.estudante) = TRIM(r.estudante)
        GROUP BY r.ano, TRIM(r.turma), TRIM(r.oc), TRIM(r.estudante)
    ),
    s AS (
        SELECT *, MAX(qtd_notas) OVER (PARTITION BY ano, turma, oc) AS max_turma FROM c
    )
    SELECT COUNT(*) AS n FROM s WHERE qtd_notas = 0 OR qtd_notas <> max_turma
),
c15_ap_nota_vazia AS (
    SELECT COUNT(*) AS n
    FROM public.staging_notas n
    JOIN public.staging_resultado r
      ON r.ano = n.ano AND TRIM(r.turma) = TRIM(n.turma) AND TRIM(r.estudante) = TRIM(n.estudante)
    WHERE UPPER(TRIM(COALESCE(r.res_final, ''))) LIKE 'AP%'
      AND NULLIF(TRIM(n.nota), '') IS NULL
),
c16_faixa AS (
    SELECT (
        SELECT COUNT(*) FROM public.staging_notas
        WHERE (CASE WHEN TRIM(nota) ~ '^-?[0-9]+([.,][0-9]+)?$'
                    THEN REPLACE(TRIM(nota), ',', '.')::numeric END) NOT BETWEEN 0 AND 100
           OR (falta IS NOT NULL AND falta < 0)
    ) + (
        SELECT COUNT(*) FROM public.staging_resultado
        WHERE (porc_faltas IS NOT NULL AND (porc_faltas < 0 OR porc_faltas > 100))
           OR (dias_letivos IS NOT NULL AND (dias_letivos <= 0 OR dias_letivos > 366))
           OR (CASE WHEN TRIM(tot_faltas) ~ '^-?[0-9]+([.,][0-9]+)?$'
                    THEN REPLACE(TRIM(tot_faltas), ',', '.')::numeric END) < 0
    ) AS n
),
c17_variacao AS (
    SELECT (
        SELECT COUNT(*) FROM (
            SELECT ano, TRIM(turma), TRIM(oc)
            FROM public.staging_resultado
            GROUP BY ano, TRIM(turma), TRIM(oc)
            HAVING COUNT(DISTINCT COALESCE(dias_letivos::text, '(VAZIO)')) > 1
                OR COUNT(DISTINCT COALESCE(NULLIF(TRIM(ch_anual), ''), '(VAZIO)')) > 1
        ) a
    ) + (
        SELECT COUNT(*) FROM (
            SELECT n.ano, TRIM(n.turma), TRIM(r.oc), TRIM(n.disciplina)
            FROM public.staging_notas n
            JOIN public.staging_resultado r
              ON r.ano = n.ano AND TRIM(r.turma) = TRIM(n.turma) AND TRIM(r.estudante) = TRIM(n.estudante)
            GROUP BY n.ano, TRIM(n.turma), TRIM(r.oc), TRIM(n.disciplina)
            HAVING COUNT(DISTINCT COALESCE(NULLIF(TRIM(n.ch), ''), '(VAZIO)')) > 1
        ) b
    ) AS n
),
c18_sujeira AS (
    SELECT (
        SELECT COUNT(*) FROM public.staging_resultado, cfg
        WHERE estudante ~ cfg.re_sujeira OR turma ~ cfg.re_sujeira OR oc ~ cfg.re_sujeira
    ) + (
        SELECT COUNT(*) FROM (
            SELECT DISTINCT turma, estudante, disciplina FROM public.staging_notas, cfg
            WHERE estudante ~ cfg.re_sujeira OR turma ~ cfg.re_sujeira OR disciplina ~ cfg.re_sujeira
        ) x
    ) AS n
),
c19_sistec_rev AS (
    SELECT (
        SELECT COUNT(*) FROM public.staging_sistec s
        WHERE NULLIF(TRIM(s.estudante), '') IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM public.staging_resultado r WHERE TRIM(r.estudante) = TRIM(s.estudante))
          AND NOT EXISTS (SELECT 1 FROM public.estudantes e WHERE e.nome = TRIM(s.estudante))
    ) + (
        SELECT COUNT(*) FROM public.staging_sistec s
        JOIN public.estudantes e ON e.nome = TRIM(s.estudante)
        WHERE NULLIF(TRIM(e.cd_sistec), '') IS NOT NULL
          AND NULLIF(TRIM(s.cd_sistec), '') IS NOT NULL
          AND NULLIF(TRIM(e.cd_sistec), '') <> NULLIF(TRIM(s.cd_sistec), '')
    ) AS n
)
SELECT check_id, verificacao, qtd, status FROM (
    SELECT 1  AS ord, 'C01' AS check_id, 'Campos obrigatorios vazios (staging_resultado / staging_notas)'         AS verificacao, n AS qtd, CASE WHEN n = 0 THEN 'OK' ELSE 'BLOQUEANTE' END AS status FROM c01_vazios
    UNION ALL
    SELECT 2,  'C02', 'Duplicatas internas em staging_resultado',                                                  n, CASE WHEN n = 0 THEN 'OK' ELSE 'BLOQUEANTE' END FROM c02_dup_res
    UNION ALL
    SELECT 3,  'C03', 'Duplicatas internas em staging_notas',                                                      n, CASE WHEN n = 0 THEN 'OK' ELSE 'BLOQUEANTE' END FROM c03_dup_not
    UNION ALL
    SELECT 4,  'C04', 'Notas orfas (sem correspondente em staging_resultado)',                                     n, CASE WHEN n = 0 THEN 'OK' ELSE 'BLOQUEANTE' END FROM c04_orfas
    UNION ALL
    SELECT 5,  'C05', 'Conflitos em staging_sistec (duplicatas ou colisao de cd_sistec)',                          n, CASE WHEN n = 0 THEN 'OK' ELSE 'BLOQUEANTE' END FROM c05_sistec_bloq
    UNION ALL
    SELECT 6,  'C06', 'Estudantes novos com possivel match em producao (grafia ou nome parecido)',                 n, CASE WHEN n = 0 THEN 'OK' ELSE 'REVISAR'    END FROM c06_est_match
    UNION ALL
    SELECT 7,  'C07', 'Estudantes novos em turmas de 2a/3a serie (conferir se transferidos)',                      n, CASE WHEN n = 0 THEN 'OK' ELSE 'REVISAR'    END FROM c07_vet_novos
    UNION ALL
    SELECT 8,  'C08', 'OCs novas parecidas com outra OC (pontuacao/espaco diferente)',                             n, CASE WHEN n = 0 THEN 'OK' ELSE 'REVISAR'    END FROM c08_ocs_parecidas
    UNION ALL
    SELECT 9,  'C09', 'Disciplinas novas dentro de OCs ja existentes em producao',                                 n, CASE WHEN n = 0 THEN 'OK' ELSE 'REVISAR'    END FROM c09_disc_oc_antiga
    UNION ALL
    SELECT 10, 'C10', 'Disciplinas com grafia divergente na mesma OC dentro da staging',                           n, CASE WHEN n = 0 THEN 'OK' ELSE 'REVISAR'    END FROM c10_disc_grafia_stg
    UNION ALL
    SELECT 11, 'C11', 'Sobreposicao: matriculas ou notas da staging ja existentes em producao',                    n, CASE WHEN n = 0 THEN 'OK' ELSE 'REVISAR'    END FROM c11_sobreposicao
    UNION ALL
    SELECT 12, 'C12', 'Anos letivos distintos na staging (esperado: 1)',                                           n, CASE WHEN n = 1 THEN 'OK' ELSE 'REVISAR'    END FROM c12_anos
    UNION ALL
    SELECT 13, 'C13', 'Mesmo estudante em mais de uma turma no mesmo ano',                                         n, CASE WHEN n = 0 THEN 'OK' ELSE 'REVISAR'    END FROM c13_multi_turma
    UNION ALL
    SELECT 14, 'C14', 'Alunos com 0 notas ou qtd de notas diferente dos colegas da turma/OC',                      n, CASE WHEN n = 0 THEN 'OK' ELSE 'REVISAR'    END FROM c14_anom_notas
    UNION ALL
    SELECT 15, 'C15', 'Alunos aprovados (AP) com campo nota vazio',                                                n, CASE WHEN n = 0 THEN 'OK' ELSE 'REVISAR'    END FROM c15_ap_nota_vazia
    UNION ALL
    SELECT 16, 'C16', 'Valores fora da faixa (nota 0..100, porc_faltas 0..100, negativos)',                        n, CASE WHEN n = 0 THEN 'OK' ELSE 'REVISAR'    END FROM c16_faixa
    UNION ALL
    SELECT 17, 'C17', 'Variacao de dias_letivos/ch_anual na turma ou ch na disciplina',                            n, CASE WHEN n = 0 THEN 'OK' ELSE 'REVISAR'    END FROM c17_variacao
    UNION ALL
    SELECT 18, 'C18', 'Espacos duplos, quebras de linha, NBSP ou encoding corrompido',                             n, CASE WHEN n = 0 THEN 'OK' ELSE 'REVISAR'    END FROM c18_sujeira
    UNION ALL
    SELECT 19, 'C19', 'staging_sistec: aluno sem correspondencia ou cd_sistec divergente de prod',                 n, CASE WHEN n = 0 THEN 'OK' ELSE 'REVISAR'    END FROM c19_sistec_rev
) resumo
ORDER BY ord;

\echo ''
\echo '=============================================================================='
\echo ' [1] RESUMO POR ANO, TURMA E OC (inclui min/max porc_faltas p/ checar escala)'
\echo '     Se max_porc_faltas ficar <= 1.0 com alunos faltosos, pode estar decimal.'
\echo '=============================================================================='
SELECT
    r.ano,
    TRIM(r.turma) AS turma,
    TRIM(r.oc) AS oc,
    CASE WHEN o.id IS NULL THEN 'OC NOVA' ELSE 'OC EXISTENTE' END AS status_oc,
    COUNT(DISTINCT TRIM(r.estudante)) AS total_alunos,
    COUNT(DISTINCT CASE WHEN e.id IS NOT NULL THEN TRIM(r.estudante) END) AS ja_em_prod,
    COUNT(DISTINCT CASE WHEN e.id IS NULL     THEN TRIM(r.estudante) END) AS novos,
    MIN(r.porc_faltas) AS min_porc_faltas,
    MAX(r.porc_faltas) AS max_porc_faltas
FROM public.staging_resultado r
LEFT JOIN public.ocs o ON o.codigo = TRIM(r.oc)
LEFT JOIN public.estudantes e ON e.nome = TRIM(r.estudante)
GROUP BY r.ano, TRIM(r.turma), TRIM(r.oc), o.id
ORDER BY r.ano, turma, oc;

\echo ''
\echo '=============================================================================='
\echo ' [2] DETALHE C01/C02/C03/C04: VAZIOS, DUPLICATAS E NOTAS ORFAS (BLOQUEANTES)'
\echo '     Esperado: 0 linhas. Qualquer linha aqui impede a migracao.'
\echo '=============================================================================='
SELECT 'VAZIO_RESULTADO' AS tipo, ano, turma, estudante, oc AS detalhe, 1::bigint AS qtd
FROM public.staging_resultado
WHERE ano IS NULL OR NULLIF(TRIM(turma), '') IS NULL
   OR NULLIF(TRIM(oc), '') IS NULL OR NULLIF(TRIM(estudante), '') IS NULL
UNION ALL
SELECT 'VAZIO_NOTAS', ano, turma, estudante, disciplina, 1::bigint
FROM public.staging_notas
WHERE ano IS NULL OR NULLIF(TRIM(turma), '') IS NULL
   OR NULLIF(TRIM(estudante), '') IS NULL OR NULLIF(TRIM(disciplina), '') IS NULL
UNION ALL
SELECT 'DUP_RESULTADO', ano, TRIM(turma), TRIM(estudante), '', COUNT(*)
FROM public.staging_resultado
GROUP BY ano, TRIM(turma), TRIM(estudante)
HAVING COUNT(*) > 1
UNION ALL
SELECT 'DUP_NOTAS', ano, TRIM(turma), TRIM(estudante), TRIM(disciplina), COUNT(*)
FROM public.staging_notas
GROUP BY ano, TRIM(turma), TRIM(estudante), TRIM(disciplina)
HAVING COUNT(*) > 1
UNION ALL
SELECT 'NOTA_ORFA', n.ano, TRIM(n.turma), TRIM(n.estudante), TRIM(n.disciplina), 1::bigint
FROM public.staging_notas n
LEFT JOIN public.staging_resultado r
  ON r.ano = n.ano AND TRIM(r.turma) = TRIM(n.turma) AND TRIM(r.estudante) = TRIM(n.estudante)
WHERE r.estudante IS NULL
ORDER BY tipo, ano, turma, estudante;

\echo ''
\echo '=============================================================================='
\echo ' [3] DETALHE C05 e C19: CONFLITOS, DIVERGENCIAS E ORFAOS NA STAGING_SISTEC'
\echo '     Esperado: 0 linhas.'
\echo '=============================================================================='
SELECT 'BLOQ_DUP_ESTUDANTE' AS tipo, TRIM(estudante) AS estudante, '' AS cd_staging, '' AS info_prod
FROM public.staging_sistec
WHERE NULLIF(TRIM(estudante), '') IS NOT NULL
GROUP BY TRIM(estudante) HAVING COUNT(*) > 1
UNION ALL
SELECT 'BLOQ_DUP_CD_SISTEC', STRING_AGG(TRIM(estudante), ' | '), NULLIF(TRIM(cd_sistec), ''), ''
FROM public.staging_sistec
WHERE NULLIF(TRIM(cd_sistec), '') IS NOT NULL
GROUP BY NULLIF(TRIM(cd_sistec), '') HAVING COUNT(*) > 1
UNION ALL
SELECT 'BLOQ_COLISAO_PROD', TRIM(s.estudante), NULLIF(TRIM(s.cd_sistec), ''), 'Ja pertence a: ' || e.nome
FROM public.staging_sistec s
JOIN public.estudantes e ON e.cd_sistec = NULLIF(TRIM(s.cd_sistec), '')
WHERE e.nome <> TRIM(s.estudante)
UNION ALL
SELECT 'REV_ORFAO_IGNORADO', TRIM(s.estudante), COALESCE(s.cd_sistec, ''), 'Nao existe em resultado nem prod'
FROM public.staging_sistec s
WHERE NULLIF(TRIM(s.estudante), '') IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM public.staging_resultado r WHERE TRIM(r.estudante) = TRIM(s.estudante))
  AND NOT EXISTS (SELECT 1 FROM public.estudantes e WHERE e.nome = TRIM(s.estudante))
UNION ALL
SELECT 'REV_CD_DIVERGENTE', TRIM(s.estudante), NULLIF(TRIM(s.cd_sistec), ''), 'Prod ja possui: ' || e.cd_sistec
FROM public.staging_sistec s
JOIN public.estudantes e ON e.nome = TRIM(s.estudante)
WHERE NULLIF(TRIM(e.cd_sistec), '') IS NOT NULL
  AND NULLIF(TRIM(s.cd_sistec), '') IS NOT NULL
  AND NULLIF(TRIM(e.cd_sistec), '') <> NULLIF(TRIM(s.cd_sistec), '')
ORDER BY tipo, estudante;

\echo ''
\echo '=============================================================================='
\echo ' [4] DETALHE C06 e C07: ESTUDANTES NOVOS SUSPEITOS (MATCH OU 2a/3a SERIE)'
\echo '     Calouros normais da 1a serie sem match foram omitidos para nao poluir.'
\echo '=============================================================================='
WITH prod_norm AS (
    SELECT nome, nome_norm,
           split_part(nome_norm, ' ', 1) AS p1,
           split_part(nome_norm, ' ', 2) AS p2,
           regexp_replace(nome_norm, '^.* ', '') AS ult
    FROM (
        SELECT nome,
               translate(lower(regexp_replace(trim(nome), '\s+', ' ', 'g')),
                         'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc') AS nome_norm
        FROM public.estudantes
    ) x
),
stg_novos AS (
    SELECT turma, estudante_staging, nome_norm,
           split_part(nome_norm, ' ', 1) AS p1,
           split_part(nome_norm, ' ', 2) AS p2,
           regexp_replace(nome_norm, '^.* ', '') AS ult
    FROM (
        SELECT DISTINCT TRIM(r.turma) AS turma, TRIM(r.estudante) AS estudante_staging,
               translate(lower(regexp_replace(trim(r.estudante), '\s+', ' ', 'g')),
                         'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc') AS nome_norm
        FROM public.staging_resultado r
        WHERE NULLIF(TRIM(r.estudante), '') IS NOT NULL
          AND NOT EXISTS (SELECT 1 FROM public.estudantes e WHERE e.nome = TRIM(r.estudante))
    ) y
)
SELECT
    CASE
        WHEN p.nome IS NOT NULL AND p.nome_norm = s.nome_norm THEN 'MATCH_GRAFIA_ACENTO'
        WHEN p.nome IS NOT NULL                               THEN 'MATCH_NOME_PARECIDO'
        ELSE 'NOVO_EM_2A_OU_3A'
    END AS motivo,
    s.turma,
    s.estudante_staging,
    p.nome AS possivel_match_producao
FROM stg_novos s
LEFT JOIN prod_norm p
  ON p.nome_norm = s.nome_norm
  OR (
      s.turma !~ '^1'
      AND s.p1 = p.p1
      AND (
          (s.ult <> s.p1 AND s.ult = p.ult)
          OR (s.p2 <> '' AND s.p2 = p.p2 AND s.p2 NOT IN ('da','de','do','das','dos','e'))
      )
  )
WHERE p.nome IS NOT NULL OR s.turma !~ '^1'
ORDER BY motivo, s.turma, s.estudante_staging, p.nome;

\echo ''
\echo '=============================================================================='
\echo ' [5] DETALHE C08: OCs NOVAS PARECIDAS COM OUTRA OC (PONTUACAO/ESPACO)'
\echo '     Esperado: 0 linhas. Evita criar OC duplicada (ex: OCT-03 vs OCT.03).'
\echo '=============================================================================='
WITH stg_ocs AS (
    SELECT DISTINCT TRIM(oc) AS oc_stg,
           regexp_replace(lower(trim(oc)), '[^a-z0-9]', '', 'g') AS oc_norm
    FROM public.staging_resultado
    WHERE NULLIF(TRIM(oc), '') IS NOT NULL
),
prod_ocs AS (
    SELECT codigo AS oc_prod,
           regexp_replace(lower(trim(codigo)), '[^a-z0-9]', '', 'g') AS oc_norm
    FROM public.ocs
)
SELECT 'STAGING_VS_PROD' AS origem, s.oc_stg AS oc_staging, p.oc_prod AS oc_parecida
FROM stg_ocs s
JOIN prod_ocs p ON p.oc_norm = s.oc_norm AND p.oc_prod <> s.oc_stg
UNION ALL
SELECT 'STAGING_VS_STAGING', s1.oc_stg, s2.oc_stg
FROM stg_ocs s1
JOIN stg_ocs s2 ON s1.oc_norm = s2.oc_norm AND s1.oc_stg < s2.oc_stg
ORDER BY origem, oc_staging;

\echo ''
\echo '=============================================================================='
\echo ' [6] DETALHE C09 e C10: DISCIPLINAS NOVAS EM OC ANTIGA OU GRAFIA DIVERGENTE'
\echo '     Esperado: 0 linhas. Pega erros de digitacao entre planilhas ou vs prod.'
\echo '=============================================================================='
WITH stg_disc AS (
    SELECT DISTINCT TRIM(r.oc) AS oc, o.id AS oc_id, TRIM(n.disciplina) AS disc_staging,
           translate(lower(regexp_replace(trim(n.disciplina), '\s+', ' ', 'g')),
                     'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc') AS disc_norm
    FROM public.staging_notas n
    JOIN public.staging_resultado r
      ON r.ano = n.ano AND TRIM(r.turma) = TRIM(n.turma) AND TRIM(r.estudante) = TRIM(n.estudante)
    JOIN public.ocs o ON o.codigo = TRIM(r.oc)
),
prod_disc AS (
    SELECT oc_id, nome,
           translate(lower(regexp_replace(trim(nome), '\s+', ' ', 'g')),
                     'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc') AS disc_norm
    FROM public.disciplinas
)
SELECT 'NOVA_EM_OC_ANTIGA' AS tipo, s.oc, s.disc_staging AS detalhe, p.nome AS possivel_match
FROM stg_disc s
LEFT JOIN prod_disc p ON p.oc_id = s.oc_id AND p.disc_norm = s.disc_norm
WHERE NOT EXISTS (
    SELECT 1 FROM public.disciplinas d WHERE d.oc_id = s.oc_id AND d.nome = s.disc_staging
)
UNION ALL
SELECT 'GRAFIA_DIVERGENTE_STG', TRIM(r.oc),
       STRING_AGG(DISTINCT TRIM(n.disciplina), ' | ' ORDER BY TRIM(n.disciplina)),
       'Padronizar antes de migrar'
FROM public.staging_notas n
JOIN public.staging_resultado r
  ON r.ano = n.ano AND TRIM(r.turma) = TRIM(n.turma) AND TRIM(r.estudante) = TRIM(n.estudante)
GROUP BY TRIM(r.oc),
         translate(lower(regexp_replace(trim(n.disciplina), '\s+', ' ', 'g')),
                   'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc')
HAVING COUNT(DISTINCT TRIM(n.disciplina)) > 1
ORDER BY tipo, oc, detalhe;

\echo ''
\echo '=============================================================================='
\echo ' [7] DETALHE C11: SOBREPOSICAO COM REGISTROS JA EXISTENTES EM PRODUCAO'
\echo '     A migracao pula registros ja existentes (nao sobrescreve divergencias).'
\echo '=============================================================================='
SELECT
    'MATRICULAS' AS tabela,
    r.ano,
    TRIM(r.turma) AS turma,
    TRIM(r.oc) AS oc,
    COUNT(*) AS ja_em_producao,
    COUNT(*) FILTER (
        WHERE COALESCE(NULLIF(TRIM(r.res_final), ''), '')  <> COALESCE(NULLIF(TRIM(m.res_final), ''), '')
           OR COALESCE(r.porc_faltas, -1)                  <> COALESCE(m.porc_faltas, -1)
           OR COALESCE(NULLIF(TRIM(r.tot_faltas), ''), '') <> COALESCE(NULLIF(TRIM(m.tot_faltas), ''), '')
    ) AS com_valor_divergente
FROM public.staging_resultado r
JOIN public.ocs o        ON o.codigo       = TRIM(r.oc)
JOIN public.estudantes e ON e.nome         = TRIM(r.estudante)
JOIN public.turmas t     ON t.ano          = r.ano
                        AND t.nome         = TRIM(r.turma)
                        AND t.oc_id        = o.id
JOIN public.matriculas m ON m.estudante_id = e.id
                        AND m.turma_id     = t.id
GROUP BY r.ano, TRIM(r.turma), TRIM(r.oc)
UNION ALL
SELECT
    'NOTAS',
    n.ano,
    TRIM(n.turma),
    TRIM(r.oc),
    COUNT(*),
    COUNT(*) FILTER (
        WHERE COALESCE(NULLIF(TRIM(n.nota), ''), '') <> COALESCE(NULLIF(TRIM(nt.nota), ''), '')
           OR COALESCE(n.falta, -1)                  <> COALESCE(nt.falta, -1)
    )
FROM public.staging_notas n
JOIN public.staging_resultado r
  ON r.ano = n.ano AND TRIM(r.turma) = TRIM(n.turma) AND TRIM(r.estudante) = TRIM(n.estudante)
JOIN public.ocs o         ON o.codigo       = TRIM(r.oc)
JOIN public.estudantes e  ON e.nome         = TRIM(n.estudante)
JOIN public.turmas t      ON t.ano          = r.ano
                         AND t.nome         = TRIM(r.turma)
                         AND t.oc_id        = o.id
JOIN public.matriculas m  ON m.estudante_id = e.id
                         AND m.turma_id     = t.id
JOIN public.disciplinas d ON d.nome         = TRIM(n.disciplina)
                         AND d.oc_id        = t.oc_id
JOIN public.notas nt      ON nt.matricula_id  = m.id
                         AND nt.disciplina_id = d.id
GROUP BY n.ano, TRIM(n.turma), TRIM(r.oc)
ORDER BY tabela, ano, turma, oc;

\echo ''
\echo '=============================================================================='
\echo ' [8] DETALHE C13: MESMO ESTUDANTE EM MAIS DE UMA TURMA NO MESMO ANO'
\echo '     Valido apenas para remanejamentos/transferencias internas.'
\echo '=============================================================================='
SELECT
    ano,
    TRIM(estudante) AS estudante,
    COUNT(*) AS qtd_turmas,
    STRING_AGG(TRIM(turma) || ' (' || TRIM(oc) || ')', ', ' ORDER BY turma) AS turmas
FROM public.staging_resultado
GROUP BY ano, TRIM(estudante)
HAVING COUNT(*) > 1
ORDER BY ano, estudante;

\echo ''
\echo '=============================================================================='
\echo ' [9] DETALHE C14 e C15: ANOMALIA DE QTD DE NOTAS OU APROVADO COM NOTA VAZIA'
\echo '     Lista alunos com 0 notas, qtd diferente dos colegas ou AP sem nota.'
\echo '=============================================================================='
WITH contagem AS (
    SELECT r.ano, TRIM(r.turma) AS turma, TRIM(r.oc) AS oc,
           TRIM(r.estudante) AS estudante, TRIM(r.res_final) AS res_final,
           COUNT(n.disciplina) AS qtd_notas
    FROM public.staging_resultado r
    LEFT JOIN public.staging_notas n
      ON n.ano = r.ano AND TRIM(n.turma) = TRIM(r.turma) AND TRIM(n.estudante) = TRIM(r.estudante)
    GROUP BY r.ano, TRIM(r.turma), TRIM(r.oc), TRIM(r.estudante), TRIM(r.res_final)
),
stats AS (
    SELECT *, MAX(qtd_notas) OVER (PARTITION BY ano, turma, oc) AS max_turma FROM contagem
)
SELECT 'QTD_NOTAS_ANOMALA' AS tipo, ano, turma, estudante,
       'qtd=' || qtd_notas || ' (turma=' || max_turma || ', res=' || COALESCE(res_final, '') || ')' AS detalhe
FROM stats
WHERE qtd_notas = 0 OR qtd_notas <> max_turma
UNION ALL
SELECT 'AP_NOTA_VAZIA', n.ano, TRIM(n.turma), TRIM(n.estudante),
       'Disciplina sem nota: ' || TRIM(n.disciplina) || ' (res=' || TRIM(r.res_final) || ')'
FROM public.staging_notas n
JOIN public.staging_resultado r
  ON r.ano = n.ano AND TRIM(r.turma) = TRIM(n.turma) AND TRIM(r.estudante) = TRIM(n.estudante)
WHERE UPPER(TRIM(COALESCE(r.res_final, ''))) LIKE 'AP%'
  AND NULLIF(TRIM(n.nota), '') IS NULL
ORDER BY tipo, ano, turma, estudante;

\echo ''
\echo '=============================================================================='
\echo ' [10] DETALHE C16: VALORES FORA DA FAIXA (NOTA 0..100, PORC_FALTAS 0..100)'
\echo '      Esperado: 0 linhas.'
\echo '=============================================================================='
SELECT 'NOTA_FORA_0_100' AS tipo, ano, TRIM(turma) AS turma, TRIM(estudante) AS estudante,
       TRIM(disciplina) || ' -> nota=' || nota AS detalhe
FROM public.staging_notas
WHERE (CASE WHEN TRIM(nota) ~ '^-?[0-9]+([.,][0-9]+)?$'
            THEN REPLACE(TRIM(nota), ',', '.')::numeric END) NOT BETWEEN 0 AND 100
UNION ALL
SELECT 'FALTA_NEGATIVA', ano, TRIM(turma), TRIM(estudante),
       TRIM(disciplina) || ' -> falta=' || falta::text
FROM public.staging_notas
WHERE falta IS NOT NULL AND falta < 0
UNION ALL
SELECT 'PORC_FALTAS_FORA_0_100', ano, TRIM(turma), TRIM(estudante),
       'porc_faltas=' || porc_faltas::text
FROM public.staging_resultado
WHERE porc_faltas IS NOT NULL AND (porc_faltas < 0 OR porc_faltas > 100)
UNION ALL
SELECT 'DIAS_LETIVOS_INVALIDO', ano, TRIM(turma), TRIM(estudante),
       'dias_letivos=' || dias_letivos::text
FROM public.staging_resultado
WHERE dias_letivos IS NOT NULL AND (dias_letivos <= 0 OR dias_letivos > 366)
UNION ALL
SELECT 'TOT_FALTAS_NEGATIVO', ano, TRIM(turma), TRIM(estudante),
       'tot_faltas=' || tot_faltas
FROM public.staging_resultado
WHERE (CASE WHEN TRIM(tot_faltas) ~ '^-?[0-9]+([.,][0-9]+)?$'
            THEN REPLACE(TRIM(tot_faltas), ',', '.')::numeric END) < 0
ORDER BY tipo, ano, turma, estudante;

\echo ''
\echo '=============================================================================='
\echo ' [11] DETALHE C17: VARIACAO DE DIAS_LETIVOS / CH_ANUAL / CH NA MESMA TURMA'
\echo '      Confirme se variacoes sao legitimas (ex: dispensa/transferencia).'
\echo '=============================================================================='
SELECT 'TURMA_DIAS_LETIVOS' AS tipo, ano, TRIM(turma) AS turma, TRIM(oc) AS detalhe,
       STRING_AGG(DISTINCT COALESCE(dias_letivos::text, '(VAZIO)'), ' | '
                  ORDER BY COALESCE(dias_letivos::text, '(VAZIO)')) AS valores_encontrados
FROM public.staging_resultado
GROUP BY ano, TRIM(turma), TRIM(oc)
HAVING COUNT(DISTINCT COALESCE(dias_letivos::text, '(VAZIO)')) > 1
UNION ALL
SELECT 'TURMA_CH_ANUAL', ano, TRIM(turma), TRIM(oc),
       STRING_AGG(DISTINCT COALESCE(NULLIF(TRIM(ch_anual), ''), '(VAZIO)'), ' | '
                  ORDER BY COALESCE(NULLIF(TRIM(ch_anual), ''), '(VAZIO)'))
FROM public.staging_resultado
GROUP BY ano, TRIM(turma), TRIM(oc)
HAVING COUNT(DISTINCT COALESCE(NULLIF(TRIM(ch_anual), ''), '(VAZIO)')) > 1
UNION ALL
SELECT 'DISCIPLINA_CH', n.ano, TRIM(n.turma), TRIM(n.disciplina) || ' (' || TRIM(r.oc) || ')',
       STRING_AGG(DISTINCT COALESCE(NULLIF(TRIM(n.ch), ''), '(VAZIO)'), ' | '
                  ORDER BY COALESCE(NULLIF(TRIM(n.ch), ''), '(VAZIO)'))
FROM public.staging_notas n
JOIN public.staging_resultado r
  ON r.ano = n.ano AND TRIM(r.turma) = TRIM(n.turma) AND TRIM(r.estudante) = TRIM(n.estudante)
GROUP BY n.ano, TRIM(n.turma), TRIM(r.oc), TRIM(n.disciplina)
HAVING COUNT(DISTINCT COALESCE(NULLIF(TRIM(n.ch), ''), '(VAZIO)')) > 1
ORDER BY tipo, ano, turma, detalhe;

\echo ''
\echo '=============================================================================='
\echo ' [12] DETALHE C18: ESPACOS DUPLOS, QUEBRAS DE LINHA, NBSP OU ENCODING QUEBRADO'
\echo '      Esperado: 0 linhas.'
\echo '=============================================================================='
WITH cfg AS (
    SELECT
        E'[\r\n\t]| {2,}|' || chr(160) || '|' || chr(65533)
        || '|' || chr(195) || '[' || chr(160) || '-' || chr(191)
        || chr(8364) || chr(8218) || chr(402) || chr(8225) || chr(8240)
        || chr(352) || chr(338) || chr(381) || chr(8216) || chr(8217)
        || chr(8220) || chr(8221) || chr(8226) || chr(8211) || chr(8212)
        || chr(353) || chr(339) || chr(382) || chr(376) || ']'
        || '|' || chr(194) || '[' || chr(160) || '-' || chr(191) || ']' AS re_sujeira
)
SELECT 'staging_resultado' AS origem, turma, estudante, oc AS detalhe
FROM public.staging_resultado, cfg
WHERE estudante ~ cfg.re_sujeira OR turma ~ cfg.re_sujeira OR oc ~ cfg.re_sujeira
UNION ALL
SELECT DISTINCT 'staging_notas', turma, estudante, disciplina
FROM public.staging_notas, cfg
WHERE estudante ~ cfg.re_sujeira OR turma ~ cfg.re_sujeira OR disciplina ~ cfg.re_sujeira;

\echo ''
\echo '=============================================================================='
\echo ' [13] PADRONIZACAO DE VALORES: res_final E NOTAS NAO NUMERICAS'
\echo '      Confira se todas as siglas e conceitos seguem o padrao da escola.'
\echo '=============================================================================='
SELECT 'res_final' AS campo, COALESCE(NULLIF(TRIM(res_final), ''), '(VAZIO)') AS valor, COUNT(*) AS qtd
FROM public.staging_resultado
GROUP BY COALESCE(NULLIF(TRIM(res_final), ''), '(VAZIO)')
UNION ALL
SELECT 'nota_nao_numerica', TRIM(nota), COUNT(*)
FROM public.staging_notas
WHERE NULLIF(TRIM(nota), '') IS NOT NULL
  AND TRIM(nota) !~ '^-?[0-9]+([.,][0-9]+)?$'
GROUP BY TRIM(nota)
ORDER BY campo, qtd DESC;