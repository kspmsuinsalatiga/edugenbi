-- GENBI MISSION · Reset unfinished score when a team starts a fresh attempt.
-- Only updates the current assessment row; previous answers and game sessions remain in history.
CREATE OR REPLACE FUNCTION public.participant_join_station(p_station_id uuid, p_access_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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
  where a.team_id = v_team_id
    and a.mission_key = v_station.mission_key;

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
    set score = 0,
        completed = false,
        notes = 'Permainan pos sedang berlangsung. Nilai baru dihitung dari sesi ini.',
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
