-- GENBI MISSION · Pos 4 CBPR Yes/No rounds
-- Applied to Supabase project gavsepqkjudrtjftuafa on 2026-12-07.
-- Pos 4: round 1 is the zero-point puzzle gate; rounds 2-21 are 20 Yes/No statements.
-- Each Yes/No round is worth 5 points (100 points total).
-- For every team joining a Pos 4 station, the puzzle stays first and the 20 quiz
-- statements are inserted in an independently randomized order.

alter table private.game_questions
  drop constraint if exists game_questions_answer_mode_check;
alter table private.game_questions
  add constraint game_questions_answer_mode_check
  check (answer_mode in ('single','multi','matching'));

alter table private.game_questions
  drop constraint if exists game_questions_round_no_check;
alter table private.game_questions
  add constraint game_questions_round_no_check
  check (round_no >= 1 and round_no <= 21);

create or replace function public.facilitator_start_station(
  p_mission_key text,
  p_access_token text,
  p_questions jsonb
)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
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
        select 1 from jsonb_array_elements(v_item->'options') o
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

      select count(*)::integer into v_expected_count from jsonb_each(v_expected_map);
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

      select count(distinct value)::integer into v_distinct_values from jsonb_each_text(v_expected_map);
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

  if v_total>100 then
    raise exception 'Total poin satu permainan tidak boleh lebih dari 100.';
  end if;

  perform pg_advisory_xact_lock(hashtext(p_mission_key));

  update private.station_sessions set status='closed'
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

create or replace function public.participant_join_station(
  p_station_id uuid,
  p_access_token text
)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_station private.station_sessions%rowtype;
  v_team_id uuid;
  v_team_name text;
  v_session_id uuid;
  v_item jsonb;
  v_n integer := 0;
  v_completed boolean;
begin
  select a.team_id into v_team_id
  from private.team_accounts a
  where a.user_id = (select auth.uid());

  if v_team_id is null then
    raise exception 'Login akun kelompok terlebih dahulu.';
  end if;

  select * into v_station
  from private.station_sessions
  where id = p_station_id
    and access_token_hash = encode(extensions.digest(coalesce(p_access_token,''),'sha256'),'hex')
    and status = 'active'
    and expires_at > now()
  for update;

  if not found then
    raise exception 'QR pos tidak valid, kedaluwarsa, atau pos sudah ditutup.';
  end if;

  select t.team_name into v_team_name
  from public.teams t
  where t.id = v_team_id and t.is_active = true;

  if v_team_name is null then
    raise exception 'Akun kelompok tidak aktif.';
  end if;

  if v_station.active_game_session_id is not null then
    if v_station.active_team_id = v_team_id then
      return jsonb_build_object(
        'session_id',v_station.active_game_session_id,
        'mission_key',v_station.mission_key,
        'team_name',v_team_name,
        'status','already_joined'
      );
    end if;
    raise exception 'Pos sedang digunakan kelompok lain. Tunggu fasilitator menampilkan QR kelompok berikutnya.';
  end if;

  select coalesce(a.completed,false) into v_completed
  from public.facilitator_assessments a
  where a.team_id = v_team_id and a.mission_key = v_station.mission_key;

  if coalesce(v_completed,false) then
    raise exception 'Kelompok ini sudah menyelesaikan pos tersebut.';
  end if;

  insert into private.game_sessions(
    team_id,mission_key,access_token_hash,status,current_round,created_by,expires_at
  )
  values(
    v_team_id,v_station.mission_key,v_station.access_token_hash,'active',1,
    v_station.created_by,least(v_station.expires_at,now()+interval '4 hours')
  )
  returning id into v_session_id;

  for v_item in
    select q.value
    from jsonb_array_elements(v_station.questions) with ordinality as q(value,ordinality)
    order by
      case when v_station.mission_key='ekonomi' and q.ordinality=1 then 0 else 1 end,
      case when v_station.mission_key='ekonomi' and q.ordinality>1 then random() end,
      q.ordinality
  loop
    v_n := v_n + 1;
    insert into private.game_questions(
      session_id,round_no,prompt,options,correct_answer,explanation,points,media,answer_mode
    )
    values(
      v_session_id,v_n,v_item->>'prompt',v_item->'options',v_item->>'answer',
      coalesce(v_item->>'explanation',''),(v_item->>'points')::integer,
      coalesce(v_item->'media','[]'::jsonb),coalesce(v_item->>'answer_mode','single')
    );
  end loop;

  insert into public.facilitator_assessments(
    team_id,mission_key,score,completed,notes,updated_by,updated_at
  )
  values(
    v_team_id,v_station.mission_key,0,false,'Permainan pos sedang berlangsung.',
    v_station.created_by,now()
  )
  on conflict(team_id,mission_key) do update
    set completed = false,
        notes = 'Permainan pos sedang berlangsung.',
        updated_by = v_station.created_by,
        updated_at = now();

  update private.station_sessions
  set active_game_session_id = v_session_id, active_team_id = v_team_id
  where id = p_station_id;

  return jsonb_build_object(
    'session_id',v_session_id,'mission_key',v_station.mission_key,
    'team_name',v_team_name,'status','joined'
  );
end;
$function$;

create or replace function public.participant_get_game_question(
  p_session_id uuid,
  p_access_token text
)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_session private.game_sessions%rowtype;
  v_question private.game_questions%rowtype;
  v_team_id uuid;
  v_answer private.game_answers%rowtype;
  v_count integer;
begin
  select a.team_id into v_team_id
  from private.team_accounts a
  where a.user_id=(select auth.uid());

  if v_team_id is null then
    raise exception 'Login akun kelompok terlebih dahulu.';
  end if;

  select * into v_session
  from private.game_sessions
  where id=p_session_id
    and team_id=v_team_id
    and access_token_hash=encode(extensions.digest(coalesce(p_access_token,''),'sha256'),'hex')
    and expires_at>now();

  if not found then
    raise exception 'QR tidak valid, kedaluwarsa, atau bukan untuk kelompok ini.';
  end if;

  if v_session.status<>'active' then
    raise exception 'Sesi permainan sudah ditutup fasilitator.';
  end if;

  select * into v_question
  from private.game_questions
  where session_id=p_session_id and round_no=v_session.current_round;

  if not found then
    raise exception 'Ronde belum dibuka fasilitator.';
  end if;

  select * into v_answer
  from private.game_answers
  where question_id=v_question.id and team_id=v_team_id;

  select count(*)::integer into v_count
  from private.game_questions where session_id=p_session_id;

  return jsonb_build_object(
    'session_id',v_session.id,
    'mission_key',v_session.mission_key,
    'round_no',v_question.round_no,
    'round_total',v_count,
    'prompt',v_question.prompt,
    'options',v_question.options,
    'media',v_question.media,
    'points',v_question.points,
    'answer_mode',v_question.answer_mode,
    'already_answered',v_answer.id is not null,
    'answer_result',case when v_answer.id is null then null else jsonb_build_object(
      'correct',v_answer.is_correct,
      'answer',v_answer.answer_value,
      'points',v_answer.points_awarded,
      'graded',v_answer.graded_at is not null
    ) end
  );
end;
$function$;
