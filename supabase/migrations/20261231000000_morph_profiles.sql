create table if not exists public.morph_google_accounts (
    id uuid primary key default gen_random_uuid(),
    user_id uuid not null references auth.users(id) on delete cascade,
    email text not null,
    display_name text,
    avatar_url text,
    is_active boolean not null default false,
    signed_in_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    unique (user_id, email)
);

create unique index if not exists morph_google_accounts_one_active_per_user
    on public.morph_google_accounts (user_id)
    where (is_active = true);

alter table public.morph_google_accounts enable row level security;

create policy "Users can view their own Google accounts"
    on public.morph_google_accounts
    for select
    using (auth.uid() = user_id);

create policy "Users can insert their own Google accounts"
    on public.morph_google_accounts
    for insert
    with check (auth.uid() = user_id);

create policy "Users can update their own Google accounts"
    on public.morph_google_accounts
    for update
    using (auth.uid() = user_id)
    with check (auth.uid() = user_id);

create policy "Users can delete their own Google accounts"
    on public.morph_google_accounts
    for delete
    using (auth.uid() = user_id);

create or replace function public.set_morph_google_accounts_updated_at()
returns trigger
language plpgsql
as $$
begin
    new.updated_at = now();
    return new;
end;
$$;

drop trigger if exists trg_morph_google_accounts_updated_at on public.morph_google_accounts;
create trigger trg_morph_google_accounts_updated_at
    before update on public.morph_google_accounts
    for each row
    execute function public.set_morph_google_accounts_updated_at();
