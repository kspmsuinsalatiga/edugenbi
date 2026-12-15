-- Remove Final Challenge from facilitator history and station leaderboard RPCs.
CREATE OR REPLACE FUNCTION public.facilitator_game_results(p_mission_key text DEFAULT NULL::text, p_team_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if not (select public.is_genbi_facilitator()) then
    raise exception 'Akses khusus fasilitator diperlukan.';
  end if;
  if p_mission_key is not null and p_mission_key not in ('aris','peka','bi','ekonomi') then
    raise exception 'Filter pos tidak valid.';
  end if;
  if p_team_id is not null and not exists(select 1 from public.teams t where t.id=p_team_id) then
    raise exception 'Kelompok tidak ditemukan.';
  end if;
  return (
    select coalesce(
      jsonb_agg(
        jsonb_build_object(
          'session_id',gs.id,'team_id',t.id,'team_number',t.team_number,
          'team_name',t.team_name,'mission_key',gs.mission_key,'status',gs.status,
          'created_at',gs.created_at,
          'rounds',(
            select coalesce(
              jsonb_agg(
                jsonb_build_object(
                  'round_no',q.round_no,'prompt',q.prompt,'options',q.options,
                  'media',q.media,'answer_mode',q.answer_mode,'correct_answer',q.correct_answer,
                  'answer_value',a.answer_value,'is_correct',a.is_correct,
                  'points_awarded',a.points_awarded,'graded_at',a.graded_at,
                  'submitted_at',a.submitted_at,'max_points',q.points
                ) order by q.round_no
              ),'[]'::jsonb
            )
            from private.game_questions q
            left join private.game_answers a
              on a.question_id=q.id and a.session_id=q.session_id and a.team_id=gs.team_id
            where q.session_id=gs.id
          )
        ) order by gs.created_at desc
      ),'[]'::jsonb
    )
    from private.game_sessions gs
    join public.teams t on t.id=gs.team_id
    where gs.mission_key in ('aris','peka','bi','ekonomi')
      and (p_mission_key is null or gs.mission_key=p_mission_key)
      and (p_team_id is null or gs.team_id=p_team_id)
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.facilitator_station_leaderboard(p_mission_key text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
BEGIN
  IF NOT (SELECT public.is_genbi_facilitator()) THEN
    RAISE EXCEPTION 'Akses khusus fasilitator diperlukan.';
  END IF;
  IF p_mission_key NOT IN ('aris','peka','bi','ekonomi') THEN
    RAISE EXCEPTION 'Pos permainan tidak valid.';
  END IF;
  RETURN (
    SELECT COALESCE(
      jsonb_agg(
        jsonb_build_object(
          'rank',rank_no,'team_id',team_id,'team_name',team_name,
          'score',score,'completed',completed,'updated_at',updated_at
        ) ORDER BY rank_no
      ),'[]'::jsonb
    )
    FROM (
      SELECT
        row_number() OVER (
          ORDER BY COALESCE(a.score,0) DESC,COALESCE(a.completed,false) DESC,t.team_number
        )::integer AS rank_no,
        t.id AS team_id,t.team_name,
        COALESCE(a.score,0)::integer AS score,
        COALESCE(a.completed,false) AS completed,a.updated_at
      FROM public.teams t
      LEFT JOIN public.facilitator_assessments a
        ON a.team_id=t.id AND a.mission_key=p_mission_key
      WHERE t.is_active=true
    ) ranked
  );
END;
$function$;
