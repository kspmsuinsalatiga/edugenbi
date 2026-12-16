# Supabase — GENBI MISSION

Project ref: `gavsepqkjudrtjftuafa`.

## Authentication and roles

### One facilitator account
Only the exact email `genbiedu@gmail.com` is accepted by the facilitator allowlist. No facilitator sign-up is available. An `auth.users` trigger automatically adds that single Auth user to `private.facilitator_users` when an administrator creates it in Supabase Authentication → Users.

Create the one account once in the Supabase dashboard; see `supabase/facilitator-setup.sql` for a verification query. The facilitator website signs in with email/password and calls `public.is_genbi_facilitator()` before loading data. The password is not stored in this repository or in browser source.

### Participant registration + approval
Participants are created with Supabase Anonymous Auth (no email/password form). They submit:
- Full name
- School
- Requested team (one of the 10 seeded teams)

The request is inserted into `public.participant_registrations` with status `pending`. The participant can only read their own request. The one facilitator can see the pending queue and choose **Approve** or **Reject**. On approval, an RLS-protected database function creates the `team_members` membership in the selected team, enforcing a maximum of 10 participants per team. Participants cannot enter mission pages or write progress until the membership exists. Rejected applicants may correct their details and resubmit.

The old invite-code RPC `public.join_team(text)` has had client EXECUTE privileges revoked to prevent bypassing facilitator approval. Existing invite hashes remain in the private schema but are no longer used by the participant UI.

## Tables and data
- `public.teams`: the 10 event teams.
- `public.team_members`: approved anonymous Auth users mapped to teams.
- `public.participant_registrations`: pending/approved/rejected registration requests, with private-to-owner or facilitator-only reads.
- `public.mission_progress`: one record per team and mission (`aris`, `peka`, `bi`, `ekonomi`).
- `public.mission_events`: activity records.
- `public.facilitator_assessments`: official facilitator score, completion flag and notes per team/mission.
- `public.leaderboard_public`: derived leaderboard maintained by database triggers.
- `private.facilitator_users`: one-account allowlist, not exposed to anonymous/public users.
- `private.team_invites`: legacy bcrypt invite hashes; no longer used by the participant route.


## Four-post scoring (15 December 2026)

- **Pos 1 ARIS:** participants choose rice and side dishes separately. The cart may contain any available menu and quantity; checkout is allowed only while the simulated conversion remains within Rp100,000 (฿1 = Rp538). The facilitator manually evaluates whether the order is reasonable for one group and assigns 0–100 points.
- **Pos 2 PEKA:** four questions are auto-graded at 25 points each. After each submission, the server advances the session and both clients poll the new question. A completed session writes the cumulative score to `facilitator_assessments`.
- **Pos 3 EKONOMI CERDAS (`bi`):** ten matching pairs are checked server-side. Each correct pair earns 10 points; the participant receives a per-pair result with the correct match for errors.
- **Pos 4 KE-BANK SENTRALAN (`ekonomi`):** the Rupiah puzzle is scored by completion time (100 points within two minutes, then minus 5 points per additional 30 seconds, floor 20). Twenty Yes/No questions are worth 5 points each. The final post score is the rounded average of puzzle and Yes/No subtotals.
- **Leaderboard:** existing assessment trigger refreshes `leaderboard_public`; the score sum and completion count include only `aris`, `peka`, `bi`, and `ekonomi`. Legacy Final Challenge records remain in history storage but are excluded from current screens and totals.
- **Retries:** when an unfinished post starts a new session, its current assessment score resets to zero. Old game sessions and answers remain in history.
- **ARIS payment fix (16 December 2026):** the legacy `meal_portions >= 10` check has been replaced with `meal_portions >= 0`; any menu combination is accepted if the server-computed debit is within the Rp100,000 balance. Failed checkout errors are shown in the PIN dialog, requests time out visibly, and the participant checks the saved receipt before retrying.

The matching migration files are:
- `20261216_scoped_point_reset.sql` — password-confirmed reset for one team, one post across all teams, or the entire event. Resets both `mission_progress` and `facilitator_assessments`, clears awarded points for affected game sessions, closes affected sessions while keeping the station QR open, and preserves historical answer rows.
- `20261215_four_posts_auto_scoring.sql`
- `20261215_reset_partial_score_when_restarting_pos.sql`
- `20261215_hide_final_challenge_from_result_rpcs.sql`
- `20261215_validate_cbpr_puzzle_layout.sql`
- `20261216_aris_no_minimum_portions.sql`

## RLS controls
- Participants may create only their own pending request, read their own request, and delete their own rejected request to reapply.
- Only the exact allowlisted facilitator may list all registrations, update decisions, insert team membership, view cross-team progress/events, or save facilitator assessments.
- The approval RPC runs as invoker and relies on the facilitator RLS policies.
- Participant mission progress/events remain team-scoped.
- Realtime publishes `participant_registrations`, `mission_progress`, `mission_events`, `facilitator_assessments`, and `leaderboard_public`.

## Dashboard settings
Enable **Anonymous Sign-Ins** in Authentication → Sign In / Providers. Confirm `public` is exposed via Project Settings → Data API. Email/password sign-in must be enabled for the one facilitator account.

## Security item to review
The project schema inspection still reports RLS disabled on the legacy `private.team_invites` table. It is in a non-exposed private schema and has no client grants, and the old join RPC is no longer executable by client roles. Nevertheless, enable RLS as defense-in-depth when the project administrator is ready:

```sql
ALTER TABLE "private"."team_invites" ENABLE ROW LEVEL SECURITY;
```

No client policy should be added to that private legacy table. This command has not been automatically applied.

Never expose a Supabase service-role/secret key in any browser page.
