-- GENBI MISSION · Four-post automatic scoring, separate ARIS menu, and no Final Challenge.
-- Applied to project gavsepqkjudrtjftuafa.
-- Scores are written to public.facilitator_assessments; the existing trigger refreshes leaderboard_public.

CREATE OR REPLACE FUNCTION public.participant_submit_game_answer(p_session_id uuid, p_access_token text, p_answer text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_session private.game_sessions%rowtype;
  v_question private.game_questions%rowtype;
  v_team_id uuid;
  v_correct boolean := false;
  v_points integer := 0;
  v_total integer := 0;
  v_round_total integer := 0;
  v_selected text[];
  v_item text;
  v_submitted_map jsonb;
  v_expected_map jsonb;
  v_question_count integer := 0;
  v_pair_count integer := 0;
  v_distinct_values integer := 0;
  v_correct_pairs integer := 0;
  v_question_id text;
  v_value text;
  v_pair_results jsonb := '[]'::jsonb;
  v_elapsed_seconds integer := 0;
  v_puzzle_score integer := 0;
  v_yesno_score integer := 0;
  v_new_score integer := 0;
  v_completed boolean := false;
  v_next_round integer := 0;
  v_stage text := 'completed';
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
    and status='active'
    and expires_at>now()
  for update;

  if not found then
    raise exception 'QR tidak valid, kedaluwarsa, atau sesi bukan untuk kelompok ini.';
  end if;

  if v_session.mission_key not in ('peka','bi','ekonomi') then
    raise exception 'Pos ini tidak menggunakan pengiriman jawaban otomatis.';
  end if;

  select * into v_question
  from private.game_questions
  where session_id=p_session_id and round_no=v_session.current_round;

  if not found then
    raise exception 'Ronde belum dibuka.';
  end if;

  if exists(
    select 1 from private.game_answers
    where question_id=v_question.id and team_id=v_team_id
  ) then
    raise exception 'Jawaban ronde ini sudah dikirim.';
  end if;

  select count(*)::integer into v_round_total
  from private.game_questions where session_id=p_session_id;

  if v_question.answer_mode='matching' then
    begin
      v_submitted_map := p_answer::jsonb;
      v_expected_map := v_question.correct_answer::jsonb;
    exception when others then
      raise exception 'Format pasangan jawaban tidak valid.';
    end;

    if jsonb_typeof(v_submitted_map)<>'object'
       or jsonb_typeof(v_expected_map)<>'object' then
      raise exception 'Jawaban harus berupa pasangan pertanyaan dan kode jawaban.';
    end if;

    select jsonb_array_length(v_question.media)::integer into v_question_count;
    select count(*)::integer into v_pair_count from jsonb_each(v_submitted_map);

    if v_pair_count<>v_question_count then
      raise exception 'Pasangkan seluruh pertanyaan sebelum mengirim jawaban.';
    end if;

    select count(distinct value)::integer into v_distinct_values
    from jsonb_each_text(v_submitted_map);

    if v_distinct_values<>v_question_count then
      raise exception 'Satu kartu jawaban hanya boleh digunakan satu kali.';
    end if;

    for v_question_id,v_value in select key,value from jsonb_each_text(v_submitted_map)
    loop
      if not exists(
        select 1 from jsonb_array_elements(v_question.media) q
        where q->>'id'=v_question_id
      ) then
        raise exception 'Ada ID pertanyaan yang tidak dikenal.';
      end if;

      if not exists(
        select 1 from jsonb_array_elements(v_question.options) o
        where o->>'value'=v_value
      ) then
        raise exception 'Ada kartu jawaban yang tidak dikenal.';
      end if;
    end loop;

    select count(*)::integer into v_correct_pairs
    from jsonb_each_text(v_expected_map) expected
    join jsonb_each_text(v_submitted_map) submitted using (key)
    where expected.value=submitted.value;

    v_correct := v_correct_pairs=v_question_count;

    select coalesce(
      jsonb_agg(
        jsonb_build_object(
          'id',q.value->>'id',
          'number',q.value->>'number',
          'prompt',q.value->>'prompt',
          'selected',v_submitted_map->>(q.value->>'id'),
          'selected_label',(
            select o->>'label' from jsonb_array_elements(v_question.options) o
            where o->>'value'=v_submitted_map->>(q.value->>'id')
          ),
          'correct',v_expected_map->>(q.value->>'id'),
          'correct_label',(
            select o->>'label' from jsonb_array_elements(v_question.options) o
            where o->>'value'=v_expected_map->>(q.value->>'id')
          ),
          'is_correct',(v_submitted_map->>(q.value->>'id'))=(v_expected_map->>(q.value->>'id'))
        ) order by q.ordinality
      ),'[]'::jsonb
    )
    into v_pair_results
    from jsonb_array_elements(v_question.media) with ordinality as q(value,ordinality);

    -- Pos 3: 10 pairs × 10 points; only correctly matched pairs earn points.
    v_points := round((v_question.points::numeric*v_correct_pairs)/greatest(v_question_count,1))::integer;

  elsif v_question.answer_mode='single' then
    if not exists(
      select 1 from jsonb_array_elements(v_question.options) o
      where o->>'value'=p_answer
    ) then
      raise exception 'Pilihan jawaban tidak valid.';
    end if;

    v_correct := p_answer=v_question.correct_answer;

    if v_session.mission_key='ekonomi' and v_question.round_no=1 then
      if not v_correct then
        raise exception 'Puzzle belum dinyatakan selesai. Susun seluruh keping terlebih dahulu.';
      end if;
      -- The timer starts when the team joins the station. 100 points are earned
      -- within the first 2 minutes; 5 points are deducted every additional 30s,
      -- with a floor of 20 to reward a completed puzzle.
      v_elapsed_seconds := greatest(1,floor(extract(epoch from (now()-v_session.created_at)))::integer);
      v_points := greatest(20,100-(ceil(greatest(v_elapsed_seconds-120,0)::numeric/30)::integer*5));
    else
      v_points := case when v_correct then v_question.points else 0 end;
    end if;

  else
    v_selected := string_to_array(coalesce(p_answer,''),'|');

    if cardinality(v_selected)<1
       or cardinality(v_selected)<>(select count(distinct x) from unnest(v_selected) x) then
      raise exception 'Pilih jawaban yang valid tanpa pilihan ganda yang sama.';
    end if;

    foreach v_item in array v_selected
    loop
      if not exists(
        select 1 from jsonb_array_elements(v_question.options) o
        where o->>'value'=v_item
      ) then
        raise exception 'Ada pilihan yang tidak valid.';
      end if;
    end loop;

    v_correct :=
      (select array_agg(x order by x) from unnest(v_selected) x)
      =
      (select array_agg(x order by x) from unnest(string_to_array(v_question.correct_answer,'|')) x);
    v_points := case when v_correct then v_question.points else 0 end;
  end if;

  -- Auto-graded answers are marked immediately so the host and team can advance together.
  insert into private.game_answers(
    session_id,question_id,team_id,user_id,answer_value,is_correct,points_awarded,graded_at,graded_by
  )
  values(
    p_session_id,v_question.id,v_team_id,(select auth.uid()),p_answer,v_correct,v_points,now(),null
  );

  if v_session.mission_key='peka' then
    v_completed := v_question.round_no>=v_round_total;

    insert into public.facilitator_assessments(
      team_id,mission_key,score,completed,notes,updated_by,updated_at
    )
    values(
      v_team_id,'peka',v_points,v_completed,
      case when v_completed then 'Empat soal PEKA selesai. Penilaian otomatis: 25 poin per jawaban benar.'
      else 'PEKA berjalan. Jawaban dinilai otomatis, 25 poin per soal.' end,
      (select auth.uid()),now()
    )
    on conflict(team_id,mission_key) do update
      set score=least(100,public.facilitator_assessments.score+excluded.score),
          completed=excluded.completed,
          notes=excluded.notes,
          updated_by=(select auth.uid()),
          updated_at=now()
    returning score into v_new_score;

    if v_completed then
      update private.game_sessions set status='closed',current_round=0 where id=p_session_id;
      v_next_round:=0;
      v_stage:='completed';
    else
      v_next_round:=v_question.round_no+1;
      update private.game_sessions set current_round=v_next_round where id=p_session_id;
      v_stage:='next_question';
    end if;

  elsif v_session.mission_key='bi' then
    v_completed:=true;
    v_new_score:=v_points;

    insert into public.facilitator_assessments(
      team_id,mission_key,score,completed,notes,updated_by,updated_at
    )
    values(
      v_team_id,'bi',v_new_score,true,
      '10 pasangan dinilai otomatis. Setiap pasangan benar bernilai 10 poin.',
      (select auth.uid()),now()
    )
    on conflict(team_id,mission_key) do update
      set score=excluded.score,completed=true,notes=excluded.notes,
          updated_by=(select auth.uid()),updated_at=now();

    update private.game_sessions set status='closed',current_round=0 where id=p_session_id;
    v_next_round:=0;
    v_stage:='completed';

  elsif v_session.mission_key='ekonomi' then
    if v_question.round_no=1 then
      v_puzzle_score:=v_points;
      insert into public.facilitator_assessments(
        team_id,mission_key,score,completed,notes,updated_by,updated_at
      )
      values(
        v_team_id,'ekonomi',0,false,
        'Puzzle selesai dalam '||v_elapsed_seconds||' detik dengan nilai waktu '||v_points||'/100. Menunggu 20 soal Yes/No.',
        (select auth.uid()),now()
      )
      on conflict(team_id,mission_key) do update
        set score=0,completed=false,notes=excluded.notes,
            updated_by=(select auth.uid()),updated_at=now();

      v_next_round:=2;
      v_stage:='yes_no_started';
      update private.game_sessions set current_round=2 where id=p_session_id;

    else
      select
        coalesce(sum(case when q.round_no=1 then a.points_awarded else 0 end),0)::integer,
        coalesce(sum(case when q.round_no between 2 and 21 then a.points_awarded else 0 end),0)::integer
      into v_puzzle_score,v_yesno_score
      from private.game_questions q
      left join private.game_answers a on a.question_id=q.id and a.session_id=q.session_id
      where q.session_id=p_session_id;

      v_completed:=v_question.round_no>=v_round_total;
      if v_completed then
        v_new_score:=round((v_puzzle_score+v_yesno_score)::numeric/2)::integer;

        update public.facilitator_assessments
          set score=v_new_score,completed=true,
              notes='Pos 4 selesai otomatis. Puzzle: '||v_puzzle_score||'/100 ('||
                v_elapsed_seconds||' detik); Yes/No: '||v_yesno_score||'/100; nilai akhir rata-rata.',
              updated_by=(select auth.uid()),updated_at=now()
        where team_id=v_team_id and mission_key='ekonomi';

        update private.game_sessions set status='closed',current_round=0 where id=p_session_id;
        v_next_round:=0;
        v_stage:='completed';
      else
        update public.facilitator_assessments
          set score=0,completed=false,
              notes='Pos 4 berjalan otomatis. Nilai akhir menunggu seluruh 20 soal Yes/No.',
              updated_by=(select auth.uid()),updated_at=now()
        where team_id=v_team_id and mission_key='ekonomi';

        v_next_round:=v_question.round_no+1;
        update private.game_sessions set current_round=v_next_round where id=p_session_id;
        v_stage:='next_yes_no';
      end if;
    end if;
  end if;

  select coalesce(score,0) into v_total
  from public.facilitator_assessments
  where team_id=v_team_id and mission_key=v_session.mission_key;

  return jsonb_build_object(
    'correct',v_correct,
    'points_awarded',v_points,
    'max_points',v_question.points,
    'total_score',coalesce(v_total,0),
    'score',coalesce(v_total,0),
    'completed',v_completed,
    'score_mode','automatic',
    'stage',v_stage,
    'next_round',v_next_round,
    'explanation',v_question.explanation,
    'round_no',v_question.round_no,
    'correct_pairs',v_correct_pairs,
    'total_pairs',v_question_count,
    'pair_results',v_pair_results,
    'elapsed_seconds',v_elapsed_seconds,
    'puzzle_score',v_puzzle_score,
    'yesno_score',v_yesno_score
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.participant_get_game_question(p_session_id uuid, p_access_token text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_session private.game_sessions%rowtype;
  v_question private.game_questions%rowtype;
  v_team_id uuid;
  v_answer private.game_answers%rowtype;
  v_count integer;
  v_score integer := 0;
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

  select count(*)::integer into v_count
  from private.game_questions where session_id=p_session_id;

  if v_session.status<>'active' then
    select coalesce(score,0) into v_score
    from public.facilitator_assessments
    where team_id=v_team_id and mission_key=v_session.mission_key;

    return jsonb_build_object(
      'status','completed',
      'session_status','closed',
      'mission_key',v_session.mission_key,
      'round_no',v_session.current_round,
      'round_total',v_count,
      'score',v_score,
      'completed',true
    );
  end if;

  select * into v_question
  from private.game_questions
  where session_id=p_session_id and round_no=v_session.current_round;

  if not found then
    raise exception 'Ronde belum dibuka.';
  end if;

  select * into v_answer
  from private.game_answers
  where question_id=v_question.id and team_id=v_team_id;

  return jsonb_build_object(
    'status','active',
    'session_status',v_session.status,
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

CREATE OR REPLACE FUNCTION public.facilitator_get_game_status(p_session_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_session private.game_sessions%rowtype;
  v_question private.game_questions%rowtype;
  v_team public.teams%rowtype;
  v_answers jsonb;
  v_count integer;
  v_answered integer;
begin
  if not (select public.is_genbi_facilitator()) then
    raise exception 'Akses khusus fasilitator diperlukan.';
  end if;

  select * into v_session from private.game_sessions where id=p_session_id;
  if not found then
    raise exception 'Sesi permainan tidak ditemukan.';
  end if;

  select * into v_team from public.teams where id=v_session.team_id;
  select * into v_question
  from private.game_questions
  where session_id=p_session_id and round_no=v_session.current_round;

  select count(*)::integer into v_count
  from private.game_questions where session_id=p_session_id;

  select count(*)::integer into v_answered
  from private.game_answers where session_id=p_session_id;

  select coalesce(
    jsonb_agg(
      jsonb_build_object(
        'round_no',q.round_no,
        'prompt',q.prompt,
        'options',q.options,
        'media',q.media,
        'answer_mode',q.answer_mode,
        'correct_answer',q.correct_answer,
        'explanation',q.explanation,
        'max_points',q.points,
        'answer',a.answer_value,
        'correct',a.is_correct,
        'points',a.points_awarded,
        'graded_at',a.graded_at,
        'submitted_at',a.submitted_at,
        'elapsed_seconds',case when v_session.mission_key='ekonomi' and q.round_no=1
          then greatest(0,floor(extract(epoch from (a.submitted_at-v_session.created_at)))::integer)
          else null end
      ) order by q.round_no
    ),'[]'::jsonb
  )
  into v_answers
  from private.game_answers a
  join private.game_questions q on q.id=a.question_id
  where a.session_id=p_session_id;

  return jsonb_build_object(
    'session_id',v_session.id,
    'team_id',v_team.id,
    'team_name',v_team.team_name,
    'mission_key',v_session.mission_key,
    'status',v_session.status,
    'current_round',v_session.current_round,
    'round_total',v_count,
    'answered',v_answered,
    'current_question',
      case when v_question.id is null then null else jsonb_build_object(
        'prompt',v_question.prompt,
        'options',v_question.options,
        'media',v_question.media,
        'answer_mode',v_question.answer_mode,
        'correct_answer',v_question.correct_answer,
        'explanation',v_question.explanation,
        'points',v_question.points
      ) end,
    'answers',v_answers
  );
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
  v_new_score integer := 0;
begin
  if not (select public.is_genbi_facilitator()) then
    raise exception 'Akses khusus fasilitator diperlukan.';
  end if;

  select * into v_session from private.game_sessions where id=p_session_id for update;
  if not found then raise exception 'Sesi permainan tidak ditemukan.'; end if;

  if v_session.mission_key in ('peka','bi','ekonomi') then
    raise exception 'Penilaian pos ini otomatis. Tidak perlu input nilai manual.';
  end if;

  if p_points is null or p_points<0 then
    raise exception 'Nilai ronde tidak valid.';
  end if;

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
  if not found then raise exception 'Belum ada transaksi kelompok untuk dinilai.'; end if;

  v_old_points:=coalesce(v_answer.points_awarded,0);
  update private.game_answers
    set points_awarded=p_points,graded_at=now(),graded_by=(select auth.uid())
  where id=v_answer.id;

  update public.facilitator_assessments
    set score=least(100,greatest(0,coalesce(score,0)+p_points-v_old_points)),
        notes='Kelayakan belanja kelompok dinilai fasilitator setelah memeriksa struk Pos 1.',
        updated_by=(select auth.uid()),updated_at=now()
  where team_id=v_session.team_id and mission_key='aris'
  returning score into v_new_score;

  return jsonb_build_object(
    'team_id',v_session.team_id,'mission_key',v_session.mission_key,
    'round_no',p_round_no,'previous_points',v_old_points,'points_awarded',p_points,
    'score',coalesce(v_new_score,0),'stage','graded'
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.participant_submit_aris_cart(p_session_id uuid, p_access_token text, p_items jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_user_id uuid := (select auth.uid());
  v_team_id uuid;
  v_session private.game_sessions%rowtype;
  v_question private.game_questions%rowtype;
  v_existing private.aris_purchases%rowtype;
  v_item jsonb;
  v_def jsonb;
  v_menu jsonb;
  v_cart jsonb := '[]'::jsonb;
  v_qty integer;
  v_qty_text text;
  v_count integer;
  v_distinct_count integer;
  v_total_baht integer := 0;
  v_rice_qty integer := 0;
  v_protein_qty integer := 0;
  v_meal_portions integer := 0;
  v_price integer;
  v_id text;
  v_idr_spent integer;
  v_receipt jsonb;
  v_total_score integer := 0;
begin
  if v_user_id is null then
    raise exception 'Login akun kelompok terlebih dahulu.';
  end if;

  select a.team_id into v_team_id
  from private.team_accounts a
  where a.user_id = v_user_id;

  if v_team_id is null then
    raise exception 'Akun kelompok tidak ditemukan.';
  end if;

  select * into v_session
  from private.game_sessions
  where id = p_session_id
    and team_id = v_team_id
    and mission_key = 'aris'
    and access_token_hash = encode(extensions.digest(coalesce(p_access_token,''),'sha256'),'hex')
  for update;

  if not found then
    raise exception 'Sesi Pos 1 tidak dikenali atau bukan milik kelompok ini.';
  end if;

  if v_session.status <> 'active' or v_session.expires_at <= now() then
    return jsonb_build_object(
      'status','closed',
      'message','Sesi Pos 1 sudah ditutup atau kedaluwarsa. Kembali ke beranda dan scan QR pos yang terbaru.'
    );
  end if;

  select * into v_question
  from private.game_questions
  where session_id = p_session_id and round_no = v_session.current_round
  for update;

  if not found then
    raise exception 'Sesi belanja belum dibuka fasilitator.';
  end if;

  select * into v_existing
  from private.aris_purchases
  where session_id = p_session_id;

  if found then
    select coalesce(score,0) into v_total_score
    from public.facilitator_assessments
    where team_id = v_team_id and mission_key = 'aris';

    return jsonb_build_object(
      'status','paid',
      'receipt',jsonb_build_object(
        'items',v_existing.items,
        'total_baht',v_existing.total_baht,
        'idr_spent',v_existing.idr_spent,
        'remaining_idr',100000-v_existing.idr_spent,
        'meal_portions',v_existing.meal_portions,
        'exchange_rate',538,
        'points_awarded',0
      ),
      'points_awarded',0,
      'total_score',coalesce(v_total_score,0),
      'score_mode','facilitator'
    );
  end if;

  if exists (
    select 1 from private.game_answers
    where session_id = p_session_id and question_id = v_question.id and team_id = v_team_id
  ) then
    raise exception 'Transaksi untuk sesi ini sudah diproses.';
  end if;

  if coalesce(jsonb_typeof(p_items),'') <> 'array' then
    raise exception 'Keranjang belanja tidak valid.';
  end if;

  select count(*)::integer, count(distinct value->>'id')::integer
  into v_count, v_distinct_count
  from jsonb_array_elements(p_items);

  if v_count < 1 or v_count > 33 or v_count <> v_distinct_count then
    raise exception 'Daftar pesanan kosong atau berisi item ganda yang tidak valid.';
  end if;

  v_menu := jsonb_build_object(
    'main-geprek',jsonb_build_object('name','Ayam Geprek','category','Lauk tambahan','price',17),
    'main-telur',jsonb_build_object('name','Telur Balado','category','Lauk tambahan','price',10),
    'main-tempe-tahu',jsonb_build_object('name','Tempe & Tahu','category','Lauk tambahan','price',7),
    'main-ayam-kecap',jsonb_build_object('name','Ayam Kecap','category','Lauk tambahan','price',18),
    'main-ayam-suwir',jsonb_build_object('name','Ayam Suwir','category','Lauk tambahan','price',16),
    'main-nasi-goreng',jsonb_build_object('name','Nasi Goreng','category','Nasi','price',28),
    'side-ayam-goreng',jsonb_build_object('name','Ayam Goreng','category','Lauk tambahan','price',15),
    'side-telur',jsonb_build_object('name','Telur Ceplok','category','Lauk tambahan','price',9),
    'side-tempe',jsonb_build_object('name','Tempe Goreng','category','Lauk tambahan','price',4),
    'side-tahu',jsonb_build_object('name','Tahu Goreng','category','Lauk tambahan','price',2),
    'side-perkedel',jsonb_build_object('name','Perkedel','category','Lauk tambahan','price',4),
    'side-bakwan',jsonb_build_object('name','Bakwan Jagung','category','Lauk tambahan','price',4),
    'nasi-putih',jsonb_build_object('name','Nasi Putih','category','Nasi','price',6),
    'sayur-sop',jsonb_build_object('name','Sayur Sop','category','Sayuran dan pelengkap','price',9),
    'sayur-bayam',jsonb_build_object('name','Sayur Bayam','category','Sayuran dan pelengkap','price',6),
    'oseng-tempe',jsonb_build_object('name','Oseng Tempe','category','Sayuran dan pelengkap','price',6),
    'soto',jsonb_build_object('name','Soto','category','Sayuran dan pelengkap','price',9),
    'sambal',jsonb_build_object('name','Sambal','category','Sayuran dan pelengkap','price',2),
    'lalapan',jsonb_build_object('name','Lalapan','category','Sayuran dan pelengkap','price',2),
    'snack-gorengan',jsonb_build_object('name','Gorengan','category','Jajanan kantin','price',2),
    'snack-cilok',jsonb_build_object('name','Cilok','category','Jajanan kantin','price',6),
    'snack-telur-gulung',jsonb_build_object('name','Telur Gulung','category','Jajanan kantin','price',4),
    'snack-cireng',jsonb_build_object('name','Cireng','category','Jajanan kantin','price',4),
    'snack-sosis',jsonb_build_object('name','Sosis Bakar','category','Jajanan kantin','price',6),
    'snack-risoles',jsonb_build_object('name','Risoles','category','Jajanan kantin','price',4),
    'snack-pisang',jsonb_build_object('name','Pisang Goreng','category','Jajanan kantin','price',4),
    'drink-water-glass',jsonb_build_object('name','Air Putih Gelas','category','Minuman','price',2),
    'drink-water-bottle',jsonb_build_object('name','Air Putih Botol','category','Minuman','price',6),
    'drink-ice-tea',jsonb_build_object('name','Es Teh','category','Minuman','price',7),
    'drink-hot-tea',jsonb_build_object('name','Teh Hangat','category','Minuman','price',6),
    'drink-orange',jsonb_build_object('name','Es Jeruk','category','Minuman','price',9),
    'drink-pop-ice',jsonb_build_object('name','Pop Ice','category','Minuman','price',13),
    'drink-juice',jsonb_build_object('name','Jus','category','Minuman','price',19)
  );

  for v_item in select value from jsonb_array_elements(p_items)
  loop
    v_id := v_item->>'id';
    v_qty_text := v_item->>'qty';

    if v_id is null or coalesce(v_qty_text,'') !~ '^[0-9]{1,3}$' then
      raise exception 'Jumlah item tidak valid.';
    end if;

    v_qty := v_qty_text::integer;
    if v_qty < 1 or v_qty > 999 then
      raise exception 'Jumlah menu tidak valid.';
    end if;

    v_def := v_menu -> v_id;
    if v_def is null then
      raise exception 'Ada menu yang tidak tersedia.';
    end if;

    v_price := (v_def->>'price')::integer;
    v_total_baht := v_total_baht + (v_price * v_qty);

    if v_id in ('nasi-putih','main-nasi-goreng') then
      v_rice_qty := v_rice_qty + v_qty;
    end if;
    if v_id in (
      'main-geprek','main-telur','main-tempe-tahu','main-ayam-kecap','main-ayam-suwir',
      'side-ayam-goreng','side-telur','side-tempe','side-tahu','side-perkedel','side-bakwan'
    ) then
      v_protein_qty := v_protein_qty + v_qty;
    end if;

    v_cart := v_cart || jsonb_build_array(jsonb_build_object(
      'id',v_id,
      'name',v_def->>'name',
      'category',v_def->>'category',
      'quantity',v_qty,
      'unit_baht',v_price,
      'line_total_baht',v_price*v_qty
    ));
  end loop;

  v_meal_portions := least(v_rice_qty,v_protein_qty);
  v_idr_spent := v_total_baht * 538;

  if v_idr_spent > 100000 then
    return jsonb_build_object(
      'status','insufficient',
      'total_baht',v_total_baht,
      'idr_spent',v_idr_spent,
      'remaining_idr',100000,
      'meal_portions',v_meal_portions,
      'message','Total pesanan melebihi saldo kelompok Rp100.000.'
    );
  end if;

  v_receipt := jsonb_build_object(
    'items',v_cart,
    'total_baht',v_total_baht,
    'idr_spent',v_idr_spent,
    'remaining_idr',100000-v_idr_spent,
    'meal_portions',v_meal_portions,
    'exchange_rate',538,
    'points_awarded',0
  );

  insert into private.aris_purchases(
    session_id,team_id,user_id,items,total_baht,idr_spent,meal_portions
  )
  values(
    p_session_id,v_team_id,v_user_id,v_cart,v_total_baht,v_idr_spent,v_meal_portions
  );

  insert into private.game_answers(
    session_id,question_id,team_id,user_id,answer_value,is_correct,points_awarded
  )
  values(
    p_session_id,v_question.id,v_team_id,v_user_id,v_receipt::text,true,0
  );

  select coalesce(score,0) into v_total_score
  from public.facilitator_assessments
  where team_id=v_team_id and mission_key='aris';

  return jsonb_build_object(
    'status','paid',
    'receipt',v_receipt,
    'points_awarded',0,
    'total_score',coalesce(v_total_score,0),
    'score_mode','facilitator'
  );
end;
$function$;

-- Keep only the four fixed posts in the station and manual score APIs.
DO $$
DECLARE v_def text;
BEGIN
  v_def := pg_get_functiondef('public.facilitator_start_station(text,text,jsonb)'::regprocedure);
  v_def := replace(v_def, 'p_mission_key not in (''aris'',''peka'',''ekonomi'',''bi'',''final'')',
                             'p_mission_key not in (''aris'',''peka'',''ekonomi'',''bi'')');
  EXECUTE v_def;

  v_def := pg_get_functiondef('public.facilitator_set_team_score(uuid,text,integer,text,boolean,text)'::regprocedure);
  v_def := replace(v_def, 'p_mission_key not in (''aris'',''peka'',''ekonomi'',''bi'',''final'')',
                             'p_mission_key not in (''aris'')');
  EXECUTE v_def;

  v_def := pg_get_functiondef('public.facilitator_set_game_round(uuid,integer)'::regprocedure);
  v_def := replace(v_def, 'if v_session.mission_key=''ekonomi'' then',
                             'if v_session.mission_key in (''peka'',''bi'',''ekonomi'') then');
  EXECUTE v_def;

  v_def := pg_get_functiondef('public.facilitator_reset_points(uuid)'::regprocedure);
  v_def := replace(v_def, 'values (''aris''),(''peka''),(''ekonomi''),(''bi''),(''final'')',
                             'values (''aris''),(''peka''),(''ekonomi''),(''bi'')');
  v_def := replace(v_def, '''mission_count'',5', '''mission_count'',4');
  EXECUTE v_def;
END;
$$;

-- The leaderboard continues to use its existing trigger, but only totals the four posts.
CREATE OR REPLACE FUNCTION private.refresh_team_leaderboard(p_team_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'private'
AS $function$
BEGIN
  INSERT INTO public.leaderboard_public(
    team_id, team_number, team_name, school_name, total_score, completed_count, updated_at, is_active
  )
  SELECT
    t.id,
    t.team_number,
    t.team_name,
    t.school_name,
    COALESCE(SUM(fa.score) FILTER (WHERE fa.mission_key IN ('aris','peka','bi','ekonomi')),0)::integer,
    COUNT(*) FILTER (WHERE fa.mission_key IN ('aris','peka','bi','ekonomi') AND fa.completed)::smallint,
    now(),
    t.is_active
  FROM public.teams t
  LEFT JOIN public.facilitator_assessments fa ON fa.team_id = t.id
  WHERE t.id = p_team_id
  GROUP BY t.id, t.team_number, t.team_name, t.school_name, t.is_active
  ON CONFLICT (team_id) DO UPDATE SET
    team_number = EXCLUDED.team_number,
    team_name = EXCLUDED.team_name,
    school_name = EXCLUDED.school_name,
    total_score = EXCLUDED.total_score,
    completed_count = EXCLUDED.completed_count,
    is_active = EXCLUDED.is_active,
    updated_at = now();
END;
$function$;

-- Refresh the leaderboard so legacy Final Challenge scores are excluded immediately.
SELECT private.refresh_team_leaderboard(t.id) FROM public.teams t;
