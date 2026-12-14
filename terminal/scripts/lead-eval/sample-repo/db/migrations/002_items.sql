create table items (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null references users(id),
  title text not null,
  borrower text,
  due_at timestamptz,
  created_at timestamptz not null default now()
);
