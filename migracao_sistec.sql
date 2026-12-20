\encoding UTF8

-- ==============================================================================
-- SCRIPT DE MIGRACAO SISTEC: STAGING_SISTEC -> PUBLIC.ESTUDANTES (COM DRY-RUN)
-- Atualiza apenas estudantes que ja existem em producao e estao sem cd_sistec
-- ==============================================================================

DO $$
DECLARE
    -- Mude para FALSE apenas apos validar os logs do DRY-RUN
    -- TRUE -> Realizar validacoes e testes, sem aplicar alteracoes
    -- FALSE -> Aplicar alteracoes em definitivo
    v_dry_run        BOOLEAN := TRUE;

    v_re_sujeira     TEXT :=
        E'[\r\n\t]| {2,}|' || chr(160) || '|' || chr(65533)
        || '|' || chr(195) || '[' || chr(160) || '-' || chr(191)
        || chr(8364) || chr(8218) || chr(402) || chr(8225) || chr(8240)
        || chr(352) || chr(338) || chr(381) || chr(8216) || chr(8217)
        || chr(8220) || chr(8221) || chr(8226) || chr(8211) || chr(8212)
        || chr(353) || chr(339) || chr(382) || chr(376) || ']'
        || '|' || chr(194) || '[' || chr(160) || '-' || chr(191) || ']';

    v_stg_total      INT;
    v_stg_validos    INT;
    v_sem_codigo     INT;
    v_err_count      INT;
    v_err_detalhe    TEXT;
    v_est_upd        INT;
    v_conferidos     INT;
    v_preservados    INT;
BEGIN
    RAISE NOTICE '==========================================================';
    RAISE NOTICE ' INICIANDO MIGRACAO STAGING_SISTEC -> PUBLIC (DRY-RUN = %)', v_dry_run;
    RAISE NOTICE '==========================================================';

    -- ==========================================================================
    -- 0. PRE-VALIDACOES
    -- ==========================================================================

    -- 0.1 Staging vazia
    SELECT COUNT(*) INTO v_stg_total FROM public.staging_sistec;
    IF v_stg_total = 0 THEN
        RAISE EXCEPTION '[ABORTADO] staging_sistec esta vazia.';
    END IF;

    -- 0.2 Linhas sem nome de estudante
    SELECT COUNT(*) INTO v_err_count
    FROM public.staging_sistec
    WHERE NULLIF(TRIM(estudante), '') IS NULL;

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] staging_sistec possui % linha(s) com campo estudante vazio.', v_err_count;
    END IF;

    -- 0.3 Aviso caso existam linhas sem cd_sistec preenchido (serao ignoradas)
    SELECT COUNT(*) INTO v_sem_codigo
    FROM public.staging_sistec
    WHERE NULLIF(TRIM(cd_sistec), '') IS NULL;

    IF v_sem_codigo > 0 THEN
        RAISE NOTICE '[AVISO] % linha(s) em staging_sistec estao sem cd_sistec e serao ignoradas.', v_sem_codigo;
    END IF;

    SELECT COUNT(*) INTO v_stg_validos
    FROM public.staging_sistec
    WHERE NULLIF(TRIM(cd_sistec), '') IS NOT NULL;

    IF v_stg_validos = 0 THEN
        RAISE EXCEPTION '[ABORTADO] Nenhuma linha em staging_sistec possui cd_sistec preenchido.';
    END IF;

    -- 0.4 Espacos duplos, quebras de linha, NBSP ou encoding corrompido
    SELECT COUNT(*) INTO v_err_count
    FROM public.staging_sistec
    WHERE estudante ~ v_re_sujeira
       OR COALESCE(cd_sistec, '') ~ v_re_sujeira
       OR COALESCE(ciclo, '')     ~ v_re_sujeira
       OR COALESCE(curso, '')     ~ v_re_sujeira;

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] staging_sistec possui % linha(s) com espacos duplos, quebras de linha, NBSP ou encoding corrompido.', v_err_count;
    END IF;

    -- 0.5 Estudante duplicado na staging_sistec
    SELECT COUNT(*), LEFT(STRING_AGG(est, ', ' ORDER BY est), 400)
    INTO v_err_count, v_err_detalhe
    FROM (
        SELECT TRIM(estudante) AS est
        FROM public.staging_sistec
        GROUP BY TRIM(estudante)
        HAVING COUNT(*) > 1
    ) t;

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] staging_sistec possui % estudante(s) duplicado(s): %', v_err_count, v_err_detalhe;
    END IF;

    -- 0.6 cd_sistec duplicado na staging_sistec
    SELECT COUNT(*), LEFT(STRING_AGG(cd, ', ' ORDER BY cd), 400)
    INTO v_err_count, v_err_detalhe
    FROM (
        SELECT NULLIF(TRIM(cd_sistec), '') AS cd
        FROM public.staging_sistec
        WHERE NULLIF(TRIM(cd_sistec), '') IS NOT NULL
        GROUP BY NULLIF(TRIM(cd_sistec), '')
        HAVING COUNT(*) > 1
    ) t;

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] staging_sistec possui % cd_sistec duplicado(s): %', v_err_count, v_err_detalhe;
    END IF;

    -- 0.7 Colisao: cd_sistec ja pertence a outro estudante em producao
    SELECT COUNT(*), LEFT(STRING_AGG(item, '; ' ORDER BY item), 400)
    INTO v_err_count, v_err_detalhe
    FROM (
        SELECT NULLIF(TRIM(s.cd_sistec), '') || ' (staging: ' || TRIM(s.estudante) || ' vs prod: ' || e.nome || ')' AS item
        FROM public.staging_sistec s
        JOIN public.estudantes e
          ON e.cd_sistec = NULLIF(TRIM(s.cd_sistec), '')
        WHERE e.nome <> TRIM(s.estudante)
    ) t;

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] % cd_sistec ja associado(s) a outro estudante em producao: %', v_err_count, v_err_detalhe;
    END IF;

    -- 0.8 Estudantes na staging_sistec nao encontrados em public.estudantes
    SELECT COUNT(*), LEFT(STRING_AGG(TRIM(s.estudante), ', ' ORDER BY TRIM(s.estudante)), 400)
    INTO v_err_count, v_err_detalhe
    FROM public.staging_sistec s
    WHERE NULLIF(TRIM(s.cd_sistec), '') IS NOT NULL
      AND NOT EXISTS (
          SELECT 1 FROM public.estudantes e WHERE e.nome = TRIM(s.estudante)
      );

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] % estudante(s) de staging_sistec nao encontrado(s) em public.estudantes (verifique grafia/acento): %', v_err_count, v_err_detalhe;
    END IF;
    
    -- 0.9 Bloquear tentativa de atribuir um cd_sistec diferente a quem ja possui
    SELECT COUNT(*), LEFT(STRING_AGG(e.nome || ' (prod=' || e.cd_sistec || ', stg=' || TRIM(s.cd_sistec) || ')', '; ' ORDER BY e.nome), 400)
    INTO v_err_count, v_err_detalhe
    FROM public.staging_sistec s
    JOIN public.estudantes e ON e.nome = TRIM(s.estudante)
    WHERE NULLIF(TRIM(s.cd_sistec), '') IS NOT NULL
      AND NULLIF(TRIM(e.cd_sistec), '') IS NOT NULL
      AND e.cd_sistec <> NULLIF(TRIM(s.cd_sistec), '');

    IF v_err_count > 0 THEN
        RAISE EXCEPTION '[ABORTADO] % estudante(s) ja possui(em) outro cd_sistec em producao: %', v_err_count, v_err_detalhe;
    END IF;

    RAISE NOTICE '[ETAPA 0] Pre-validacoes aprovadas (% linha(s) valida(s) com cd_sistec).', v_stg_validos;

    -- ==========================================================================
    -- 1. ATUALIZAR ESTUDANTES SEM cd_sistec
    --    (Preserva intactos os registros que ja possuem cd_sistec em producao)
    -- ==========================================================================
    UPDATE public.estudantes e
    SET
        cd_sistec    = NULLIF(TRIM(s.cd_sistec), ''),
        ciclo_sistec = COALESCE(NULLIF(TRIM(s.ciclo), ''), e.ciclo_sistec),
        curso_sistec = COALESCE(NULLIF(TRIM(s.curso), ''), e.curso_sistec)
    FROM public.staging_sistec s
    WHERE e.nome = TRIM(s.estudante)
      AND NULLIF(TRIM(e.cd_sistec), '') IS NULL
      AND NULLIF(TRIM(s.cd_sistec), '') IS NOT NULL;

    GET DIAGNOSTICS v_est_upd = ROW_COUNT;
    RAISE NOTICE '[ETAPA 1] Estudantes: % registro(s) atualizado(s) com SISTEC.', v_est_upd;

    -- ==========================================================================
    -- 2. RECONCILIACAO POS-CARGA
    -- ==========================================================================
    SELECT COUNT(*) INTO v_conferidos
    FROM public.staging_sistec s
    JOIN public.estudantes e ON e.nome = TRIM(s.estudante)
    WHERE NULLIF(TRIM(s.cd_sistec), '') IS NOT NULL
      AND e.cd_sistec = NULLIF(TRIM(s.cd_sistec), '');

    SELECT COUNT(*), LEFT(STRING_AGG(e.nome || ' (prod=' || e.cd_sistec || ', stg=' || TRIM(s.cd_sistec) || ')', '; ' ORDER BY e.nome), 400)
    INTO v_preservados, v_err_detalhe
    FROM public.staging_sistec s
    JOIN public.estudantes e ON e.nome = TRIM(s.estudante)
    WHERE NULLIF(TRIM(s.cd_sistec), '') IS NOT NULL
      AND NULLIF(TRIM(e.cd_sistec), '') IS NOT NULL
      AND e.cd_sistec <> NULLIF(TRIM(s.cd_sistec), '');

    IF v_preservados > 0 THEN
        RAISE NOTICE '[INFO] % estudante(s) ja tinham outro cd_sistec em producao e foram preservados: %', v_preservados, v_err_detalhe;
    END IF;

    RAISE NOTICE '[ETAPA 2] Conferencia SISTEC: % iguais + % preservados = % de %.',
                 v_conferidos, v_preservados, (v_conferidos + v_preservados), v_stg_validos;

    IF (v_conferidos + v_preservados) <> v_stg_validos THEN
        RAISE EXCEPTION '[ABORTADO] Divergencia na reconciliacao SISTEC (% de %).', (v_conferidos + v_preservados), v_stg_validos;
    END IF;

    -- ==========================================================================
    -- 3. CONTROLE DE DRY-RUN
    -- ==========================================================================
    IF v_dry_run THEN
        RAISE EXCEPTION 'DRY-RUN CONCLUIDO COM SUCESSO - ROLLBACK EXECUTADO (NENHUM DADO FOI ALTERADO).';
    END IF;

    RAISE NOTICE '==========================================================';
    RAISE NOTICE ' MIGRACAO SISTEC CONCLUIDA COM SUCESSO!                   ';
    RAISE NOTICE '==========================================================';
END $$;