-- GENBI MISSION hotfix — allow the Pos 3 matching interaction mode.
-- Apply this once if restoring the schema from an older project backup.

alter table private.game_questions
  drop constraint if exists game_questions_answer_mode_check;

alter table private.game_questions
  add constraint game_questions_answer_mode_check
  check (answer_mode in ('single', 'multi', 'matching'));
