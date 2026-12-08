-- GENBI MISSION · Pos 4 CBPR two-stage score and automatic progression
-- Applied to Supabase project gavsepqkjudrtjftuafa on 2026-12-08.
--
-- Pos 4 score model:
--   Round 1: puzzle score entered by facilitator, 0–100.
--   Rounds 2–21: 20 Yes/No statements, 5 points each (0–100 total).
--   Final Pos 4 score = ROUND((puzzle score + Yes/No total) / 2).
--   The participant and facilitator clients poll the current round, while these
--   functions advance the session immediately after a facilitator saves a grade.
--
-- This file documents the applied function definitions. Do not run it unless
-- restoring the same database logic in a compatible GENBI schema.

CREATE OR REPLACE FUNCTION public.facilitator_start_station(p_mission_key text, p_access_token text, p_questions jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_item jsonb;
  v_question_item jsonb;
  v_value text;
  v_question_id text;
  v_expected_map jsonb;
  v_option_count integer;
  v_expected_count integer;
  v_distinct_values integer;
  v_count integer;
  v_total integer := 0;
  v_n integer := 0;
  v_station_id uuid;
  v_mode text;
begin
  if not (select public.is_genbi_facilitator()) then
    raise exception 'Akses khusus fasilitator diperlukan.';
  end if;

  if p_mission_key not in ('aris','peka','ekonomi','bi','final') then
    raise exception 'Pos permainan tidak valid.';
  end if;

  if p_access_token is null or length(p_access_token) < 24 then
    raise exception 'Token QR tidak valid.';
  end if;

  if jsonb_typeof(p_questions) <> 'array' then
    raise exception 'Bank soal tidak valid.';
  end if;

  v_count := jsonb_array_length(p_questions);
  if v_count < 1 or v_count > 21 then
    raise exception 'Jumlah ronde harus 1 sampai 21.';
  end if;

  for v_item in select value from jsonb_array_elements(p_questions)
  loop
    v_n := v_n + 1;
    v_mode := coalesce(v_item->>'answer_mode','single');

    if v_mode not in ('single','multi','matching') then
      raise exception 'Mode jawaban ronde % tidak valid.',v_n;
    end if;

    if length(coalesce(v_item->>'prompt','')) < 5
       or jsonb_typeof(v_item->'options') <> 'array'
       or jsonb_array_length(v_item->'options') < 2
       or length(coalesce(v_item->>'answer','')) = 0 then
      raise exception 'Format soal ronde % tidak lengkap.',v_n;
    end if;

    if v_mode='single' then
      if not exists(
        select 1
        from jsonb_array_elements(v_item->'options') o
        where o->>'value'=v_item->>'answer'
      ) then
        raise exception 'Kunci jawaban ronde % tidak cocok dengan pilihan.',v_n;
      end if;

    elsif v_mode='multi' then
      if cardinality(string_to_array(v_item->>'answer','|')) < 2
         or cardinality(string_to_array(v_item->>'answer','|')) <>
            (select count(distinct x) from unnest(string_to_array(v_item->>'answer','|')) x) then
        raise exception 'Kunci multi-jawaban ronde % tidak valid.',v_n;
      end if;

      foreach v_value in array string_to_array(v_item->>'answer','|')
      loop
        if not exists(
          select 1 from jsonb_array_elements(v_item->'options') o
          where o->>'value'=v_value
        ) then
          raise exception 'Kunci multi-jawaban ronde % tidak cocok dengan pilihan.',v_n;
        end if;
      end loop;

    else
      if jsonb_typeof(v_item->'media') <> 'array'
         or jsonb_array_length(v_item->'media') < 2 then
        raise exception 'Daftar pertanyaan cocokkan pada ronde % belum lengkap.',v_n;
      end if;

      begin
        v_expected_map := (v_item->>'answer')::jsonb;
      exception when others then
        raise exception 'Kunci pasangan ronde % harus berupa peta JSON yang valid.',v_n;
      end;

      if jsonb_typeof(v_expected_map) <> 'object' then
        raise exception 'Kunci pasangan ronde % harus berupa objek.',v_n;
      end if;

      select count(*)::integer into v_expected_count
      from jsonb_each(v_expected_map);

      if v_expected_count <> jsonb_array_length(v_item->'media') then
        raise exception 'Jumlah kunci pasangan ronde % tidak sama dengan jumlah pertanyaan.',v_n;
      end if;

      for v_question_item in select value from jsonb_array_elements(v_item->'media')
      loop
        v_question_id := v_question_item->>'id';

        if coalesce(v_question_id,'')='' or length(coalesce(v_question_item->>'prompt','')) < 5
           or not (v_expected_map ? v_question_id) then
          raise exception 'Pertanyaan cocokkan ronde % tidak memiliki ID, teks, atau kunci yang sesuai.',v_n;
        end if;

        v_value := v_expected_map->>v_question_id;
        if not exists(
          select 1 from jsonb_array_elements(v_item->'options') o
          where o->>'value'=v_value
        ) then
          raise exception 'Kunci jawaban cocokkan ronde % tidak ditemukan di daftar pilihan.',v_n;
        end if;
      end loop;

      select count(distinct value)::integer into v_distinct_values
      from jsonb_each_text(v_expected_map);

      if v_distinct_values <> v_expected_count then
        raise exception 'Setiap pertanyaan ronde % harus memiliki jawaban yang berbeda.',v_n;
      end if;

      select count(distinct o->>'value')::integer into v_option_count
      from jsonb_array_elements(v_item->'options') o;

      if v_option_count <> jsonb_array_length(v_item->'options') then
        raise exception 'Daftar jawaban ronde % memiliki kode yang duplikat.',v_n;
      end if;
    end if;

    if coalesce((v_item->>'points')::integer,0)<0
       or (v_item->>'points')::integer>100 then
      raise exception 'Poin ronde % tidak valid.',v_n;
    end if;

    if v_item ? 'media' and jsonb_typeof(v_item->'media')<>'array' then
      raise exception 'Media ronde % harus berupa daftar.',v_n;
    end if;

    v_total := v_total + (v_item->>'points')::integer;
  end loop;

  if v_total > (case when p_mission_key='ekonomi' then 200 else 100 end) then
    raise exception 'Total poin satu permainan tidak boleh lebih dari 100.';
  end if;

  perform pg_advisory_xact_lock(hashtext(p_mission_key));

  update private.station_sessions
     set status='closed'
   where mission_key=p_mission_key and status='active';

  update private.game_sessions gs
     set status='closed'
    from private.station_sessions st
   where st.mission_key=p_mission_key
     and st.active_game_session_id=gs.id
     and gs.status='active';

  insert into private.station_sessions(
    mission_key,access_token_hash,questions,status,created_by,expires_at
  ) values (
    p_mission_key,
    encode(extensions.digest(p_access_token,'sha256'),'hex'),
    p_questions,'active',(select auth.uid()),now()+interval '8 hours'
  )
  returning id into v_station_id;

  return v_station_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.facilitator_grade_game_answer(p_session_id uuid, p_round_no integer, p_points integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_session private.game_sessions%rowtype;
  v_question private.game_questions%rowtype;
  v_answer private.game_answers%rowtype;
  v_old_points integer := 0;
  v_current_score integer := 0;
  v_new_score integer := 0;
  v_puzzle_score integer := 0;
  v_yesno_score integer := 0;
  v_puzzle_graded integer := 0;
  v_yesno_graded integer := 0;
  v_score_ready boolean := false;
  v_stage text := 'graded';
begin
  if not (select public.is_genbi_facilitator()) then
    raise exception 'Akses khusus fasilitator diperlukan.';
  end if;
  if p_points is null or p_points<0 then
    raise exception 'Nilai ronde tidak valid.';
  end if;

  select * into v_session from private.game_sessions where id=p_session_id for update;
  if not found then raise exception 'Sesi permainan tidak ditemukan.'; end if;

  select * into v_question
  from private.game_questions
  where session_id=p_session_id and round_no=p_round_no;
  if not found then raise exception 'Ronde tidak ditemukan.'; end if;
  if p_points>v_question.points then
    raise exception 'Nilai ronde maksimal % poin.',v_question.points;
  end if;

  select * into v_answer
  from private.game_answers
  where session_id=p_session_id and question_id=v_question.id
  for update;
  if not found then raise exception 'Belum ada jawaban kelompok untuk ronde ini.'; end if;

  v_old_points:=coalesce(v_answer.points_awarded,0);
  update private.game_answers
     set points_awarded=p_points,graded_at=now(),graded_by=(select auth.uid())
   where id=v_answer.id;

  if v_session.mission_key='ekonomi' then
    select
      coalesce(sum(case when q.round_no=1 then a.points_awarded else 0 end),0)::integer,
      coalesce(sum(case when q.round_no between 2 and 21 then a.points_awarded else 0 end),0)::integer,
      count(*) filter (where q.round_no=1 and a.graded_at is not null)::integer,
      count(*) filter (where q.round_no between 2 and 21 and a.graded_at is not null)::integer
    into v_puzzle_score,v_yesno_score,v_puzzle_graded,v_yesno_graded
    from private.game_questions q
    left join private.game_answers a on a.question_id=q.id and a.session_id=q.session_id
    where q.session_id=p_session_id;

    v_score_ready := v_puzzle_graded=1 and v_yesno_graded=20;
    if v_score_ready then
      v_new_score := round((v_puzzle_score+v_yesno_score)::numeric/2)::integer;

      update public.facilitator_assessments
         set score=v_new_score,completed=true,
             notes='Nilai Pos 4 merupakan rata-rata nilai puzzle ('||
               v_puzzle_score||'/100) dan kuis Yes/No ('||
               v_yesno_score||'/100).',
             updated_by=(select auth.uid()),updated_at=now()
       where team_id=v_session.team_id and mission_key=v_session.mission_key;

      update private.game_sessions set status='closed',current_round=0 where id=p_session_id;
      v_stage := 'completed';
    else
      update public.facilitator_assessments
         set score=0,completed=false,
             notes='Pos 4 sedang berjalan. Nilai akhir dihitung setelah puzzle dan seluruh 20 soal Yes/No dinilai.',
             updated_by=(select auth.uid()),updated_at=now()
       where team_id=v_session.team_id and mission_key=v_session.mission_key;

      if p_round_no=1 and v_session.current_round=1 then
        update private.game_sessions set current_round=2 where id=p_session_id;
        v_stage := 'yes_no_started';
      elsif p_round_no between 2 and 20 and v_session.current_round=p_round_no then
        update private.game_sessions set current_round=p_round_no+1 where id=p_session_id;
        v_stage := 'next_yes_no';
      end if;
    end if;

    return jsonb_build_object(
      'team_id',v_session.team_id,'mission_key',v_session.mission_key,
      'round_no',p_round_no,'previous_points',v_old_points,'points_awarded',p_points,
      'score',v_new_score,'puzzle_score',v_puzzle_score,'yesno_score',v_yesno_score,
      'puzzle_graded',v_puzzle_graded,'yesno_graded',v_yesno_graded,
      'completed',v_score_ready,'stage',v_stage
    );
  end if;

  select coalesce(score,0) into v_current_score
  from public.facilitator_assessments
  where team_id=v_session.team_id and mission_key=v_session.mission_key
  for update;

  update public.facilitator_assessments
     set score=least(100,greatest(0,coalesce(score,0)+p_points-v_old_points)),
         notes='Nilai ronde diinput fasilitator.',
         updated_by=(select auth.uid()),updated_at=now()
   where team_id=v_session.team_id and mission_key=v_session.mission_key
  returning score into v_new_score;

  return jsonb_build_object(
    'team_id',v_session.team_id,'mission_key',v_session.mission_key,
    'round_no',p_round_no,'previous_points',v_old_points,
    'points_awarded',p_points,'score',coalesce(v_new_score,v_current_score),
    'stage','graded'
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.facilitator_set_game_round(p_session_id uuid, p_round_no integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_session private.game_sessions%rowtype;
  v_count integer;
  v_answered integer;
  v_graded integer;
  v_done boolean;
begin
  if not (select public.is_genbi_facilitator()) then
    raise exception 'Akses khusus fasilitator diperlukan.';
  end if;
  select * into v_session from private.game_sessions where id=p_session_id for update;
  if not found then raise exception 'Sesi permainan tidak ditemukan.'; end if;
  select count(*)::integer into v_count from private.game_questions where session_id=p_session_id;
  select count(*)::integer,count(*) filter(where graded_at is not null)::integer
    into v_answered,v_graded
    from private.game_answers where session_id=p_session_id;
  if v_session.mission_key='ekonomi' then
    v_done := (v_answered=v_count and v_graded=v_count);
  else
    v_done := (v_answered=v_count);
  end if;

  if p_round_no=0 then
    update private.game_sessions set status='closed' where id=p_session_id;
    update public.facilitator_assessments
       set completed=v_done,
           notes=case when v_done then 'Semua ronde sudah dijawab dan dinilai.'
             else 'Permainan ditutup fasilitator sebelum seluruh ronde selesai dan dinilai.' end,
           updated_by=(select auth.uid()),updated_at=now()
     where team_id=v_session.team_id and mission_key=v_session.mission_key;
    return jsonb_build_object('status','closed','completed',v_done,'answered',v_answered,'graded',v_graded,'total',v_count);
  end if;

  if v_session.status<>'active' then raise exception 'Sesi permainan sudah ditutup.'; end if;
  if v_session.mission_key='ekonomi' then
    raise exception 'Pos 4 berpindah otomatis setelah fasilitator menyimpan nilai ronde.';
  end if;
  if p_round_no<1 or p_round_no>v_count then raise exception 'Nomor ronde tidak valid.'; end if;
  if p_round_no>v_session.current_round and not exists(
    select 1 from private.game_answers a
    join private.game_questions q on q.id=a.question_id
    where a.session_id=p_session_id and q.round_no=v_session.current_round
  ) then
    raise exception 'Ronde sebelumnya belum dijawab kelompok.';
  end if;
  update private.game_sessions set current_round=p_round_no where id=p_session_id;
  return jsonb_build_object('status','active','current_round',p_round_no,'answered',v_answered,'total',v_count);
end;
$function$;

