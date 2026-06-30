-- Multi-sport stats schema for Supabase (Postgres)
-- Idempotent: safe to re-run.
-- Strategy: store natural keys (sport, external_id) everywhere. FK IDs auto-fill
-- via triggers so the n8n Supabase node can upsert without resolving FKs first.

create extension if not exists "pgcrypto";

-- ---------- enums ----------
do $$ begin
  create type sport_kind as enum ('nba', 'nfl', 'soccer');
exception when duplicate_object then null; end $$;

-- ---------- teams ----------
create table if not exists teams (
  id            bigserial primary key,
  sport         sport_kind not null,
  external_id   text       not null,
  name          text       not null,
  abbreviation  text,
  league        text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (sport, external_id)
);

-- ---------- players ----------
create table if not exists players (
  id              bigserial primary key,
  sport           sport_kind not null,
  external_id     text       not null,
  full_name       text       not null,
  position        text,
  primary_team_external text,        -- natural key, fills primary_team_id via trigger
  primary_team_id bigint     references teams(id) on delete set null,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  unique (sport, external_id)
);
create index if not exists players_name_idx on players (full_name);
create index if not exists players_team_idx on players (primary_team_id);

-- ---------- games ----------
create table if not exists games (
  id            bigserial primary key,
  sport         sport_kind not null,
  external_id   text       not null,
  game_date     date,
  season        text,
  home_team_external text,           -- natural keys
  away_team_external text,
  home_team_id  bigint references teams(id),
  away_team_id  bigint references teams(id),
  home_score    int,
  away_score    int,
  status        text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (sport, external_id)
);
create index if not exists games_date_idx on games (game_date desc);
create index if not exists games_season_idx on games (sport, season);

-- ---------- per-game player stats ----------
create table if not exists player_game_stats (
  id            bigserial primary key,
  sport         sport_kind not null,
  game_external_id   text not null,
  player_external_id text not null,
  team_external_id   text,
  game_id       bigint references games(id)   on delete cascade,
  player_id     bigint references players(id) on delete cascade,
  team_id       bigint references teams(id),
  minutes       numeric,
  stats         jsonb not null default '{}'::jsonb,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (sport, game_external_id, player_external_id)
);
create index if not exists pgs_player_idx on player_game_stats (player_id);
create index if not exists pgs_game_idx   on player_game_stats (game_id);
create index if not exists pgs_stats_gin  on player_game_stats using gin (stats);

-- ---------- season aggregates ----------
create table if not exists player_season_stats (
  id            bigserial primary key,
  sport         sport_kind not null,
  season        text       not null,
  player_external_id text not null,
  player_id     bigint references players(id) on delete cascade,
  team_id       bigint references teams(id),
  games_played  int,
  stats         jsonb not null default '{}'::jsonb,
  updated_at    timestamptz not null default now(),
  unique (sport, season, player_external_id)
);

-- ---------- triggers: updated_at + auto-link FK IDs from natural keys ----------
create or replace function set_updated_at() returns trigger as $$
begin new.updated_at = now(); return new; end;
$$ language plpgsql;

create or replace function link_players_fk() returns trigger as $$
begin
  if new.primary_team_external is not null and new.primary_team_id is null then
    select id into new.primary_team_id from teams
      where sport = new.sport and external_id = new.primary_team_external;
  end if;
  return new;
end;
$$ language plpgsql;

create or replace function link_games_fk() returns trigger as $$
begin
  if new.home_team_external is not null and new.home_team_id is null then
    select id into new.home_team_id from teams
      where sport = new.sport and external_id = new.home_team_external;
  end if;
  if new.away_team_external is not null and new.away_team_id is null then
    select id into new.away_team_id from teams
      where sport = new.sport and external_id = new.away_team_external;
  end if;
  return new;
end;
$$ language plpgsql;

create or replace function link_pgs_fk() returns trigger as $$
begin
  if new.game_id is null then
    select id into new.game_id from games
      where sport = new.sport and external_id = new.game_external_id;
  end if;
  if new.player_id is null then
    select id into new.player_id from players
      where sport = new.sport and external_id = new.player_external_id;
  end if;
  if new.team_external_id is not null and new.team_id is null then
    select id into new.team_id from teams
      where sport = new.sport and external_id = new.team_external_id;
  end if;
  return new;
end;
$$ language plpgsql;

do $$
declare t text;
begin
  foreach t in array array['teams','players','games','player_game_stats','player_season_stats'] loop
    execute format('drop trigger if exists trg_set_updated_at on %I', t);
    execute format('create trigger trg_set_updated_at before update on %I
                    for each row execute function set_updated_at()', t);
  end loop;
end $$;

drop trigger if exists trg_link_players_fk on players;
create trigger trg_link_players_fk before insert or update on players
  for each row execute function link_players_fk();

drop trigger if exists trg_link_games_fk on games;
create trigger trg_link_games_fk before insert or update on games
  for each row execute function link_games_fk();

drop trigger if exists trg_link_pgs_fk on player_game_stats;
create trigger trg_link_pgs_fk before insert or update on player_game_stats
  for each row execute function link_pgs_fk();

-- ---------- convenience view ----------
create or replace view v_player_game_stats as
select
  pgs.sport,
  g.game_date,
  g.season,
  p.full_name as player,
  t.abbreviation as team,
  pgs.minutes,
  pgs.stats
from player_game_stats pgs
join games   g on g.id = pgs.game_id
join players p on p.id = pgs.player_id
left join teams t on t.id = pgs.team_id;
