-- Validate both 16-piece Rupiah puzzle layouts on the server before awarding time-based points.
DO $$
DECLARE
  v_def text;
  v_old text := $old$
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
$old$;
  v_new text := $new$
  elsif v_session.mission_key='ekonomi' and v_question.round_no=1 then
    begin
      v_submitted_map := p_answer::jsonb;
    exception when others then
      raise exception 'Susunan puzzle tidak valid. Kirim posisi seluruh keping pada kedua sisi.';
    end;

    if coalesce(jsonb_typeof(v_submitted_map->'front'),'')<>'array'
       or coalesce(jsonb_typeof(v_submitted_map->'back'),'')<>'array' then
      raise exception 'Data puzzle harus memuat sisi depan dan sisi belakang.';
    end if;

    if jsonb_array_length(v_submitted_map->'front')<>16
       or jsonb_array_length(v_submitted_map->'back')<>16 then
      raise exception 'Setiap sisi uang harus berisi tepat 16 keping.';
    end if;

    select coalesce(bool_and(
      case when value ~ '^(0|[1-9]|1[0-5])$'
        then value::integer=(ordinality-1)::integer
        else false end
    ),false)
    into v_front_complete
    from jsonb_array_elements_text(v_submitted_map->'front') with ordinality;

    select coalesce(bool_and(
      case when value ~ '^(0|[1-9]|1[0-5])$'
        then value::integer=(ordinality-1)::integer
        else false end
    ),false)
    into v_back_complete
    from jsonb_array_elements_text(v_submitted_map->'back') with ordinality;

    if not v_front_complete or not v_back_complete then
      raise exception 'Puzzle belum tepat. Pastikan semua keping berada pada slot yang benar.';
    end if;

    v_correct := true;
    -- The timer starts when the team joins the station. 100 points are earned
    -- within the first 2 minutes; 5 points are deducted every additional 30s,
    -- with a floor of 20 to reward a completed puzzle.
    v_elapsed_seconds := greatest(1,floor(extract(epoch from (now()-v_session.created_at)))::integer);
    v_points := greatest(20,100-(ceil(greatest(v_elapsed_seconds-120,0)::numeric/30)::integer*5));

  elsif v_question.answer_mode='single' then
    if not exists(
      select 1 from jsonb_array_elements(v_question.options) o
      where o->>'value'=p_answer
    ) then
      raise exception 'Pilihan jawaban tidak valid.';
    end if;

    v_correct := p_answer=v_question.correct_answer;
    v_points := case when v_correct then v_question.points else 0 end;
$new$;
BEGIN
  v_def := pg_get_functiondef('public.participant_submit_game_answer(uuid,text,text)'::regprocedure);
  IF position(v_old in v_def)=0 THEN
    RAISE EXCEPTION 'Expected puzzle scoring branch was not found; migration stopped without changing the function.';
  END IF;
  v_def := replace(v_def,'  v_value text;','  v_value text;'||E'\n  v_front_complete boolean := false;'||E'\n  v_back_complete boolean := false;');
  v_def := replace(v_def,v_old,v_new);
  EXECUTE v_def;
END;
$$;
