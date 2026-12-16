-- GENBI MISSION · Password-confirmed scoped point reset.
-- Reset scopes: one team, one mission for all active teams, or all four missions.
-- Historical game answers remain in their tables for facilitator review.

CREATE OR REPLACE FUNCTION public.facilitator_reset_scores(
  p_scope text,
  p_team_id uuid DEFAULT NULL,
  p_mission_key text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_mission_keys text[];
  v_team_count integer := 0;
  v_mission_count integer := 0;
  v_sessions_closed integer := 0;
BEGIN
  IF NOT (SELECT public.is_genbi_facilitator()) THEN
    RAISE EXCEPTION 'Akses khusus fasilitator diperlukan.';
  END IF;
  IF p_scope IS NULL OR p_scope NOT IN ('team','mission','all') THEN
    RAISE EXCEPTION 'Cakupan reset tidak valid.';
  END IF;

  IF p_scope = 'team' THEN
    IF p_team_id IS NULL THEN RAISE EXCEPTION 'Pilih kelompok yang akan direset.'; END IF;
    IF NOT EXISTS (SELECT 1 FROM public.teams t WHERE t.id=p_team_id AND t.is_active=true) THEN
      RAISE EXCEPTION 'Kelompok tidak ditemukan atau tidak aktif.';
    END IF;
    IF p_mission_key IS NOT NULL THEN RAISE EXCEPTION 'Parameter pos tidak diperlukan untuk reset kelompok.'; END IF;
    v_mission_keys := ARRAY['aris','peka','bi','ekonomi'];
    v_team_count := 1;
  ELSIF p_scope = 'mission' THEN
    IF p_team_id IS NOT NULL THEN RAISE EXCEPTION 'Parameter kelompok tidak diperlukan untuk reset pos.'; END IF;
    IF p_mission_key IS NULL OR p_mission_key NOT IN ('aris','peka','bi','ekonomi') THEN
      RAISE EXCEPTION 'Pilih salah satu dari empat pos yang tersedia.';
    END IF;
    v_mission_keys := ARRAY[p_mission_key];
    SELECT count(*)::integer INTO v_team_count FROM public.teams WHERE is_active=true;
  ELSE
    IF p_team_id IS NOT NULL OR p_mission_key IS NOT NULL THEN
      RAISE EXCEPTION 'Reset seluruhnya tidak menerima pilihan kelompok atau pos.';
    END IF;
    v_mission_keys := ARRAY['aris','peka','bi','ekonomi'];
    SELECT count(*)::integer INTO v_team_count FROM public.teams WHERE is_active=true;
  END IF;
  v_mission_count := cardinality(v_mission_keys);

  UPDATE private.game_sessions gs
     SET status='closed'
   WHERE gs.status='active'
     AND gs.mission_key=ANY(v_mission_keys)
     AND (p_scope='all' OR (p_scope='team' AND gs.team_id=p_team_id) OR p_scope='mission');
  GET DIAGNOSTICS v_sessions_closed = ROW_COUNT;

  -- Release the team from the affected active station while keeping the station QR open.
  UPDATE private.station_sessions st
     SET active_game_session_id=NULL, active_team_id=NULL
   WHERE st.status='active'
     AND st.mission_key=ANY(v_mission_keys)
     AND (
       p_scope IN ('all','mission')
       OR (p_scope='team' AND (
         st.active_team_id=p_team_id
         OR EXISTS (
           SELECT 1 FROM private.game_sessions gs
           WHERE gs.id=st.active_game_session_id AND gs.team_id=p_team_id
         )
       ))
     );

  -- Clear awarded points while preserving submitted answers and correctness for review.
  UPDATE private.game_answers a
     SET points_awarded=0, graded_at=NULL, graded_by=NULL
    FROM private.game_sessions gs
   WHERE a.session_id=gs.id
     AND gs.mission_key=ANY(v_mission_keys)
     AND (p_scope='all' OR (p_scope='team' AND gs.team_id=p_team_id) OR p_scope='mission');

  -- Participant-facing progress must be reset alongside facilitator assessment scores.
  INSERT INTO public.mission_progress(team_id,mission_key,score,completed,payload,updated_by,updated_at)
  SELECT t.id,k.mission_key,0,false,'{}'::jsonb,(SELECT auth.uid()),now()
  FROM public.teams t CROSS JOIN unnest(v_mission_keys) AS k(mission_key)
  WHERE t.is_active=true AND (p_scope<>'team' OR t.id=p_team_id)
  ON CONFLICT(team_id,mission_key) DO UPDATE
    SET score=0,completed=false,payload='{}'::jsonb,
        updated_by=(SELECT auth.uid()),updated_at=now();

  INSERT INTO public.facilitator_assessments(team_id,mission_key,score,completed,notes,updated_by,updated_at)
  SELECT t.id,k.mission_key,0,false,'Poin dan progres direset oleh fasilitator.',
         (SELECT auth.uid()),now()
  FROM public.teams t CROSS JOIN unnest(v_mission_keys) AS k(mission_key)
  WHERE t.is_active=true AND (p_scope<>'team' OR t.id=p_team_id)
  ON CONFLICT(team_id,mission_key) DO UPDATE
    SET score=0,completed=false,notes='Poin dan progres direset oleh fasilitator.',
        updated_by=(SELECT auth.uid()),updated_at=now();

  RETURN jsonb_build_object(
    'reset_scope',p_scope,'team_count',v_team_count,
    'mission_count',v_mission_count,'sessions_closed',v_sessions_closed,
    'progress_reset',true,'history_preserved',true
  );
END;
$function$;

-- Retain compatibility for previous portal builds; the new UI uses facilitator_reset_scores.
CREATE OR REPLACE FUNCTION public.facilitator_reset_points(p_team_id uuid DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
BEGIN
  IF NOT (SELECT public.is_genbi_facilitator()) THEN
    RAISE EXCEPTION 'Akses khusus fasilitator diperlukan.';
  END IF;
  IF p_team_id IS NULL THEN
    RETURN public.facilitator_reset_scores('all',NULL,NULL);
  END IF;
  RETURN public.facilitator_reset_scores('team',p_team_id,NULL);
END;
$function$;

REVOKE ALL ON FUNCTION public.facilitator_reset_scores(text,uuid,text) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.facilitator_reset_scores(text,uuid,text) TO authenticated;
REVOKE ALL ON FUNCTION public.facilitator_reset_points(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.facilitator_reset_points(uuid) TO authenticated;
