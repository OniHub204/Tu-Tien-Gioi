-- Tu Tien Gioi - Supabase schema (ban online)
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text unique not null,
  display_name text,
  level int not null default 1,
  rank_name text not null default 'Pham Nhan',
  linh_thach bigint not null default 0,
  linh_thach_vp bigint not null default 0,
  pvp_points int not null default 0,
  is_admin boolean not null default false,
  is_banned boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create table if not exists public.game_saves (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  save_data jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
create table if not exists public.market_listings (
  id uuid primary key default gen_random_uuid(),
  seller_id uuid not null references public.profiles(id) on delete cascade,
  item jsonb not null,
  price bigint not null check (price > 0),
  status text not null default 'open',
  created_at timestamptz not null default now()
);
create table if not exists public.chat_messages (
  id bigint generated always as identity primary key,
  user_id uuid references public.profiles(id) on delete set null,
  username text not null,
  content text not null check (char_length(content) <= 300),
  created_at timestamptz not null default now()
);
create table if not exists public.world_boss (
  id text primary key,
  hp bigint not null,
  max_hp bigint not null,
  ends_at timestamptz not null
);
alter table public.profiles enable row level security;
alter table public.game_saves enable row level security;
alter table public.market_listings enable row level security;
alter table public.chat_messages enable row level security;
alter table public.world_boss enable row level security;
create policy "profiles read all" on public.profiles for select using (true);
create policy "profiles update own" on public.profiles for update using (auth.uid() = id);
create policy "profiles insert own" on public.profiles for insert with check (auth.uid() = id);
create policy "saves own" on public.game_saves for all using (auth.uid() = user_id) with check (auth.uid() = user_id);
create policy "market read open" on public.market_listings for select using (true);
create policy "market insert own" on public.market_listings for insert with check (auth.uid() = seller_id);
create policy "chat read all" on public.chat_messages for select using (true);
create policy "chat insert own" on public.chat_messages for insert with check (auth.uid() = user_id);
create policy "boss read all" on public.world_boss for select using (true);
