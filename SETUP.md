# Sports stats scraper → Supabase

Scrapes Basketball-Reference (NBA), Pro-Football-Reference (NFL), and FBref (soccer) nightly and upserts into Supabase.

## 1. Create the tables in Supabase

1. Open your Supabase project → **SQL Editor** → **New query**.
2. Paste the contents of `supabase_schema.sql` and run.
3. Verify tables exist under **Table Editor**: `teams`, `players`, `games`, `player_game_stats`, `player_season_stats`.

## 2. Add credentials in n8n

You need two credentials — both point at the same Supabase project:

### a) Supabase API (for the three upsert nodes)
1. In Supabase: **Project Settings → API**. Copy the **Project URL** and the **service_role** key (not anon).
2. In n8n: **Credentials → New → Supabase API**. Paste the URL and service_role key. Save as `Supabase account`.

### b) Postgres (for the `player_game_stats` upsert, which joins on natural keys)
1. In Supabase: **Project Settings → Database → Connection string → URI** (use the **Session pooler** on port 5432 unless you’re hitting connection limits).
2. In n8n: **Credentials → New → Postgres**. Fill host, db (`postgres`), user, password, port from the URI. SSL: `require`. Save as `Supabase Postgres`.

## 3. Import the workflow

1. In n8n: **Workflows → Import from File** → pick `workflow.json`.
2. On each Supabase / Postgres node, the credential dropdown will show `REPLACE_ME` — open and select the credentials you just created.
3. Save.

## 4. Test the wiring (no DB writes yet)

1. Click **Execute Workflow**.
2. Walk down each branch (NBA / NFL / Soccer) and confirm:
   - the fetch returns HTML (200 status),
   - the HTML Extract pulls a list of hrefs,
   - the fan-out emits one item per game.
3. Expect the `TODO parse` nodes to emit empty `teams/players/stats` — that’s the next step.

## 5. Fill in the box-score parsers

Open each `* parse box score (TODO)` Code node. The expected output shape is documented at the top of the node. Easiest workflow:
- Pin the output of the preceding `fetch box score` node (right-click → **Pin data**).
- Iterate in the Code node with `cheerio` (already available) until the JSON matches the shape.
- For NFL/FBref especially, many tables are inside HTML comments — the scaffold already strips `<!--` / `-->`.

Useful starter selectors:

| Sport  | What | Where |
|---|---|---|
| NBA | per-player table | `table#box-{TEAM}-game-basic tbody tr` |
| NBA | scorebox / final | `div.scorebox` → team names, scores, date |
| NFL | passing stats   | `table#passing tbody tr` |
| NFL | rushing stats   | `table#rushing tbody tr` |
| Soccer | summary stats | `table[id^=stats_][id$=_summary] tbody tr` |

## 6. Activate the schedule

When you trust the data, flip the toggle at the top-right of the workflow to **Active**. The Schedule Trigger fires at `0 9 * * *` UTC (≈ 04:00 ET). Edit the cron expression to your timezone.

## Notes / gotchas

- **Rate limits.** Sports-Reference allows ~20 requests / 60s. The workflow processes one game at a time with a 3s wait — stay near that cap. Don’t parallelize across sports without adding more waits.
- **ToS.** These sites permit personal use. Don’t republish raw data or hammer the endpoints.
- **Team / game FKs.** The `games` upsert stores `home_team_external` / `away_team_external` from your parser. After the workflow runs, link them with:

  ```sql
  update games g set
    home_team_id = ht.id,
    away_team_id = at.id
  from teams ht, teams at
  where ht.sport = g.sport and ht.external_id = g.home_team_external
    and at.sport = g.sport and at.external_id = g.away_team_external
    and (g.home_team_id is null or g.away_team_id is null);
  ```

  (Or add `home_team_external` / `away_team_external` columns to `games` if you want to persist them; otherwise resolve inline in a Postgres node like `player_game_stats` does.)
- **First backfill.** The current trigger only grabs *yesterday's* games. To backfill, temporarily replace the `compute date` Code node with one that loops a date range, or run the workflow manually for each date.
