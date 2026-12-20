\encoding UTF8

-- ==============================================================================
-- SCRIPT DE MIGRACAO DE OCs E DISCIPLINAS: STAGING_OC -> PUBLIC (COM DRY-RUN)
-- ==============================================================================

DO $$
DECLARE
    -- Mude para FALSE apenas apos validar os logs do DRY-RUN
    -- TRUE -> Realizar validacoes e testes, sem aplicar alteracoes
    -- FALSE -> Aplicar alteracoes em definitivo
    v_dry_run          BOOLEAN := TRUE;

    v_re_sujeira       TEXT :=
        E'[\r\n\t]| {2,}|' || chr(160) || '|' || chr(65533)
        || '|' || chr(195) || '[' || chr(160) || '-' || chr(191)
        || chr(8364) || chr(8218) || chr(402) || chr(8225) || chr(8240)
        || chr(352) || chr(338) || chr(381) || chr(8216) || chr(8217)
        || chr(8220) || chr(8221) || chr(8226) || chr(8211) || chr(8212)
        || chr(353) || chr(339) || chr(382) || chr(376) || ']'
        || '|' || chr(194) || '[' || chr(160) || '-' || chr(191) || ']';

    v_err_count        INT;
    v_err_detalhe      TEXT;
    v_sem_ordem        INT;
    v_ordem_preserv    INT;
    v_ocs_ins          INT;
    v_disc_ins         INT;
    v_disc_upd         INT;
    v_stg_total        INT;
    v_disc_conferidas  INT;
BEGIN
    RAISE NOTICE '==========================================================';
    RAISE NOTICE ' INICIANDO MIGRACAO STAGING_OC -> PUBLIC (DRY-RUN = %)', v_dry_run;
    RAISE NOTICE '==========================================================';

    -- ==========================================================================
    -- 0. PRE-VALIDACOES
    -- ==========================================================================

    -- 0.1 Staging vazia
    SELECT COUNT(*) INTO v_stg_total FROM public.staging_oc;
    IF v_stg_total = 0 THEN
        RAISE EXCEPTION '[ABORTADO] staging_oc esta vazia.';
    END IF;

    -- 0.2 Campos obrigatorios vazios (oc/disciplina) ou ordem <= 0 (NULL permitido)
    SELECT COUNT(*) INTO v_err_count
    FROM public.staging_oc
    WHERE NULLIF(TRIM(oc), '') IS NULL
       OR NULLIF(TRIM(disciplina), '') IS NULL
       OR (ordem IS NOT NULL AND ordem <= 0);

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] staging_oc possui % linha(s) com oc/disciplina vazios ou ordem <= 0.', v_err_count;
    END IF;

    -- 0.3 Aviso informativo caso existam linhas com ordem NULL
    SELECT COUNT(*) INTO v_sem_ordem
    FROM public.staging_oc
    WHERE ordem IS NULL;

    IF v_sem_ordem > 0 THEN
        RAISE NOTICE '[AVISO] staging_oc possui % disciplina(s) com ordem NULL (confirme se e intencional).', v_sem_ordem;
    END IF;

    -- 0.4 Espacos duplos, quebras de linha, NBSP ou encoding corrompido (mojibake)
    SELECT COUNT(*) INTO v_err_count
    FROM public.staging_oc
    WHERE oc ~ v_re_sujeira
       OR disciplina ~ v_re_sujeira;

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] staging_oc possui % linha(s) com espacos duplos, quebras de linha, NBSP ou encoding corrompido.', v_err_count;
    END IF;

    -- 0.5 Disciplina duplicada dentro da mesma OC na staging_oc (ignorando acento/caixa)
    SELECT COUNT(*), LEFT(STRING_AGG(item, '; ' ORDER BY item), 400)
    INTO v_err_count, v_err_detalhe
    FROM (
        SELECT
            TRIM(oc) || ': ' || STRING_AGG(DISTINCT TRIM(disciplina), ' | ' ORDER BY TRIM(disciplina)) AS item
        FROM public.staging_oc
        GROUP BY TRIM(oc),
                 translate(
                     lower(regexp_replace(trim(disciplina), '\s+', ' ', 'g')),
                     'áàâãäéèêëíìîïóòôõöúùûüç',
                     'aaaaaeeeeiiiiooooouuuuc'
                 )
        HAVING COUNT(*) > 1
    ) t;

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] staging_oc possui % disciplina(s) duplicada(s) na mesma OC: %', v_err_count, v_err_detalhe;
    END IF;

    -- 0.5.1 Divergencia de acento/caixa contra public.disciplinas na mesma OC
    SELECT COUNT(*), LEFT(STRING_AGG(item, '; ' ORDER BY item), 400)
    INTO v_err_count, v_err_detalhe
    FROM (
        SELECT DISTINCT
            TRIM(s.oc) || ': "' || TRIM(s.disciplina) || '" vs prod "' || d.nome || '"' AS item
        FROM public.staging_oc s
        JOIN public.ocs o ON o.codigo = TRIM(s.oc)
        JOIN public.disciplinas d
          ON d.oc_id = o.id
         AND translate(lower(regexp_replace(trim(d.nome), '\s+', ' ', 'g')),
                       'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc')
           = translate(lower(regexp_replace(trim(s.disciplina), '\s+', ' ', 'g')),
                       'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc')
         AND d.nome <> TRIM(s.disciplina)
    ) t;

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] staging_oc possui % disciplina(s) com grafia/acento diferente de producao na mesma OC: %', v_err_count, v_err_detalhe;
    END IF;

    -- 0.6 Numero de ordem repetido dentro da mesma OC na staging_oc (ignora NULL)
    SELECT COUNT(*), LEFT(STRING_AGG(item, '; ' ORDER BY item), 400)
    INTO v_err_count, v_err_detalhe
    FROM (
        SELECT TRIM(oc) || ' (ordem ' || ordem || ')' AS item
        FROM public.staging_oc
        WHERE ordem IS NOT NULL
        GROUP BY TRIM(oc), ordem
        HAVING COUNT(*) > 1
    ) t;

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] staging_oc possui % numero(s) de ordem repetido(s) na mesma OC: %', v_err_count, v_err_detalhe;
    END IF;

    -- 0.6.1 Colisao de ordem contra outra disciplina ja cadastrada em producao na mesma OC
    SELECT COUNT(*), LEFT(STRING_AGG(item, '; ' ORDER BY item), 400)
    INTO v_err_count, v_err_detalhe
    FROM (
        SELECT DISTINCT
            TRIM(s.oc) || ' ordem ' || s.ordem || ' ("' || TRIM(s.disciplina) || '" conflita com "' || d_other.nome || '")' AS item
        FROM public.staging_oc s
        JOIN public.ocs o ON o.codigo = TRIM(s.oc)
        LEFT JOIN public.disciplinas d_self
          ON d_self.oc_id = o.id
         AND d_self.nome  = TRIM(s.disciplina)
        JOIN public.disciplinas d_other
          ON d_other.oc_id  = o.id
         AND d_other.ordem  = s.ordem
         AND d_other.nome  <> TRIM(s.disciplina)
        WHERE s.ordem IS NOT NULL
          AND (d_self.id IS NULL OR d_self.ordem IS NULL)
    ) t;

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] staging_oc possui % colisao(oes) de ordem contra disciplinas ja existentes em producao: %', v_err_count, v_err_detalhe;
    END IF;

    -- 0.7 OC parecida com outra OC (contra producao ou dentro da propria staging_oc)
    WITH stg_ocs AS (
        SELECT DISTINCT
            TRIM(oc) AS oc_stg,
            regexp_replace(lower(trim(oc)), '[^a-z0-9]', '', 'g') AS oc_norm
        FROM public.staging_oc
    ),
    conflitos AS (
        SELECT s.oc_stg || ' vs prod ' || o.codigo AS item
        FROM stg_ocs s
        JOIN public.ocs o
          ON regexp_replace(lower(trim(o.codigo)), '[^a-z0-9]', '', 'g') = s.oc_norm
         AND o.codigo <> s.oc_stg
        UNION ALL
        SELECT s1.oc_stg || ' vs staging ' || s2.oc_stg AS item
        FROM stg_ocs s1
        JOIN stg_ocs s2
          ON s1.oc_norm = s2.oc_norm
         AND s1.oc_stg < s2.oc_stg
    )
    SELECT COUNT(*), LEFT(STRING_AGG(item, '; ' ORDER BY item), 400)
    INTO v_err_count, v_err_detalhe
    FROM conflitos;

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] staging_oc possui % OC(s) com pontuacao/espaco diferente de outra OC: %', v_err_count, v_err_detalhe;
    END IF;

    RAISE NOTICE '[ETAPA 0] Pre-validacoes aprovadas (% linha(s) na staging_oc).', v_stg_total;

    -- ==========================================================================
    -- 1. IMPORTAR OCs NOVAS
    -- ==========================================================================
    INSERT INTO public.ocs (codigo)
    SELECT DISTINCT TRIM(oc)
    FROM public.staging_oc
    ON CONFLICT (codigo) DO NOTHING;

    GET DIAGNOSTICS v_ocs_ins = ROW_COUNT;
    RAISE NOTICE '[ETAPA 1] OCs: % registro(s) novo(s) inserido(s).', v_ocs_ins;

    -- ==========================================================================
    -- 2. IMPORTAR DISCIPLINAS NOVAS (COM ORDEM OPCIONAL)
    -- ==========================================================================
    INSERT INTO public.disciplinas (oc_id, ordem, nome)
    SELECT
        o.id,
        s.ordem,
        TRIM(s.disciplina)
    FROM public.staging_oc s
    JOIN public.ocs o ON o.codigo = TRIM(s.oc)
    WHERE NOT EXISTS (
        SELECT 1
        FROM public.disciplinas d
        WHERE d.oc_id = o.id
          AND d.nome  = TRIM(s.disciplina)
    );

    GET DIAGNOSTICS v_disc_ins = ROW_COUNT;
    RAISE NOTICE '[ETAPA 2] Disciplinas: % registro(s) novo(s) inserido(s).', v_disc_ins;

    -- ==========================================================================
    -- 2.1 PREENCHER ORDEM APENAS EM DISCIPLINAS EXISTENTES COM ORDEM NULA
    --     (Ordens ja definidas em producao sao preservadas intactas)
    -- ==========================================================================
    UPDATE public.disciplinas d
    SET ordem = s.ordem
    FROM public.staging_oc s
    JOIN public.ocs o ON o.codigo = TRIM(s.oc)
    WHERE d.oc_id = o.id
      AND d.nome  = TRIM(s.disciplina)
      AND d.ordem IS NULL
      AND s.ordem IS NOT NULL;

    GET DIAGNOSTICS v_disc_upd = ROW_COUNT;
    RAISE NOTICE '[ETAPA 2.1] Disciplinas: % registro(s) com ordem NULL preenchido(s).', v_disc_upd;

    -- Aviso informativo caso existam disciplinas cuja ordem ja definida divergia da staging
    SELECT COUNT(*) INTO v_ordem_preserv
    FROM public.staging_oc s
    JOIN public.ocs o         ON o.codigo = TRIM(s.oc)
    JOIN public.disciplinas d ON d.oc_id  = o.id
                             AND d.nome   = TRIM(s.disciplina)
    WHERE d.ordem IS NOT NULL
      AND s.ordem IS NOT NULL
      AND d.ordem <> s.ordem;

    IF v_ordem_preserv > 0 THEN
        RAISE NOTICE '[INFO] % disciplina(s) ja tinham ordem definida em producao e foram preservadas sem alteracao.', v_ordem_preserv;
    END IF;

    -- ==========================================================================
    -- 3. RECONCILIACAO POS-CARGA
    -- ==========================================================================
    SELECT COUNT(*) INTO v_disc_conferidas
    FROM public.staging_oc s
    JOIN public.ocs o         ON o.codigo = TRIM(s.oc)
    JOIN public.disciplinas d ON d.oc_id  = o.id
                             AND d.nome   = TRIM(s.disciplina);

    RAISE NOTICE '[ETAPA 3] Conferencia Disciplinas: % de % presentes em producao.', v_disc_conferidas, v_stg_total;

    IF v_disc_conferidas <> v_stg_total THEN
        RAISE EXCEPTION '[ABORTADO] Divergencia na reconciliacao (% conferidas vs % na staging_oc).', v_disc_conferidas, v_stg_total;
    END IF;

    -- ==========================================================================
    -- 4. CONTROLE DE DRY-RUN
    -- ==========================================================================
    IF v_dry_run THEN
        RAISE EXCEPTION 'DRY-RUN CONCLUIDO COM SUCESSO - ROLLBACK EXECUTADO (NENHUM DADO FOI ALTERADO).';
    END IF;

    RAISE NOTICE '==========================================================';
    RAISE NOTICE ' MIGRACAO DE OCs CONCLUIDA COM SUCESSO!                   ';
    RAISE NOTICE '==========================================================';
END $$;