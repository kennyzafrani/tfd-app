-- 0032: ledger accounts, source tags, transfers, tag rules, CSV import and balance checks.
-- Accounts = where money sits (Bank, Whatnot balance, Business card). Every line belongs to one account and can carry a
-- source tag (Whatnot, Gusto, Zelle, Supplies...). A Whatnot payout is a Transfer: "out of Whatnot balance" + "into Bank",
-- paired, and never counted as income or expense. Owner money in/out and opening balances are cash but not profit.
-- Cash = sum of every account (a card's balance goes negative = what's owed on it).
-- Old tfd_ledger / tfd_ledger_save stay (0031 grants them); the website uses tfd_ledger_view / tfd_ledger_entry_save.

create table if not exists ledger_accounts (
  id bigserial primary key,
  name text not null unique,
  kind text not null check (kind in ('bank','platform','card')),
  sort int not null default 0,
  checked_date date, checked_balance_cents bigint, checked_by text, checked_at timestamptz,
  created_at timestamptz not null default now());
insert into ledger_accounts (name, kind, sort) values ('Bank', 'bank', 1), ('Whatnot balance', 'platform', 2), ('Business card', 'card', 3)
  on conflict (name) do nothing;

create table if not exists ledger_rules (
  id bigserial primary key,
  match_text text not null,
  account_id bigint references ledger_accounts(id),       -- null = any account
  tag text,
  category text,                                          -- null when it's a transfer rule
  transfer_account_id bigint references ledger_accounts(id),
  created_by text not null, created_at timestamptz not null default now(),
  check (category is not null or transfer_account_id is not null));

alter table ledger_entries add column if not exists account_id bigint references ledger_accounts(id);
alter table ledger_entries add column if not exists tag text;
alter table ledger_entries add column if not exists transfer_id bigint;
alter table ledger_entries add column if not exists import_key text;
alter table ledger_entries add column if not exists import_file text;
alter table ledger_entries drop constraint if exists ledger_entries_source_check;
alter table ledger_entries add constraint ledger_entries_source_check check (source in ('manual','return','import','auto'));
update ledger_entries set account_id = (select id from ledger_accounts where name = 'Bank') where account_id is null and direction <> 'track';
alter table ledger_entries drop constraint if exists ledger_entries_account_check;
alter table ledger_entries add constraint ledger_entries_account_check check (direction = 'track' or account_id is not null);
create index if not exists ledger_transfer on ledger_entries (transfer_id) where transfer_id is not null;
create unique index if not exists ledger_import_key on ledger_entries (account_id, import_key) where import_key is not null;

alter table ledger_accounts enable row level security; alter table ledger_rules enable row level security;
revoke all on ledger_accounts, ledger_rules from anon, authenticated;

insert into ledger_rules (match_text, tag, category, transfer_account_id, account_id, created_by)
select * from (values
  ('GUSTO', 'Gusto', 'Payroll', null::bigint, null::bigint, 'setup'),
  ('ZELLE', 'Zelle', 'Needs review', null, null, 'setup'),
  ('WHATNOT', 'Whatnot', null, (select id from ledger_accounts where name = 'Whatnot balance'), (select id from ledger_accounts where name = 'Bank'), 'setup')) v
where not exists (select 1 from ledger_rules);

-- what a category is: income / expense count toward profit; the rest is cash only
create or replace function tfd_ledger_kind(p_category text) returns text language sql immutable as $$
  select case
    when p_category in ('Sales','Platform payout','Other money in') then 'income'
    when p_category in ('Platform fees','Shipping labels','Inventory','Payroll','Shipping & supplies','Software','Ads','Equipment','Bank fees','Other expense') then 'expense'
    when p_category = 'Transfer' then 'transfer'
    when p_category in ('Owner money in','Owner money out') then 'owner'
    when p_category = 'Opening balance' then 'opening'
    when p_category = 'Needs review' then 'review'
    when p_category = 'Refund' then 'track' end $$;

create or replace function tfd_ledger_money(c bigint) returns text language sql immutable as $$
  select '$' || to_char(c / 100.0, 'FM999999990.00') $$;

-- pair a Transfer line with its other side: adopt a matching unpaired line in the other account, else create it
create or replace function tfd_ledger_pair(p_id bigint, p_other bigint, p_actor text) returns text language plpgsql security definer set search_path = public as $$
declare e ledger_entries; o ledger_entries; nid bigint;
begin
  select * into e from ledger_entries where id = p_id;
  if p_other is null or p_other = e.account_id then raise exception 'Pick the other account of the transfer'; end if;
  if not exists (select 1 from ledger_accounts where id = p_other) then raise exception 'No such account'; end if;
  select * into o from ledger_entries x where x.account_id = p_other and x.deleted_at is null and x.category = 'Transfer' and x.transfer_id is null
     and x.amount_cents = e.amount_cents and x.direction <> e.direction and abs(x.entry_date - e.entry_date) <= 7 and x.id <> e.id
   order by abs(x.entry_date - e.entry_date), x.id limit 1 for update;
  if o.id is not null then
    update ledger_entries set transfer_id = e.id where id in (e.id, o.id);
    return 'matched';
  end if;
  insert into ledger_entries (entry_date, category, direction, amount_cents, description, source, account_id, tag, transfer_id, created_by)
    values (e.entry_date, 'Transfer', case when e.direction = 'in' then 'out' else 'in' end, e.amount_cents,
            'Other side of: ' || coalesce(e.description, 'transfer'), 'auto', p_other, e.tag, e.id, p_actor) returning id into nid;
  update ledger_entries set transfer_id = e.id where id = e.id;
  return 'created';
end $$;

-- first rule whose text is in the description (longest match wins)
create or replace function tfd_ledger_rule_for(p_account bigint, p_desc text) returns ledger_rules language sql stable security definer set search_path = public as $$
  select r.* from ledger_rules r where (r.account_id is null or r.account_id = p_account) and coalesce(r.transfer_account_id, -1) <> p_account
     and upper(coalesce(p_desc, '')) like '%' || upper(r.match_text) || '%'
   order by length(r.match_text) desc, r.id limit 1 $$;

-- ---------------------------------------------------------------- view
create or replace function tfd_ledger_view(p_from date, p_to date, p_account bigint, p_tag text) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); inv jsonb := tfd_inventory_value(); cash bigint; accts jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'name', a.name, 'kind', a.kind,
      'balance_cents', (select coalesce(sum(case direction when 'in' then amount_cents when 'out' then -amount_cents else 0 end), 0) from ledger_entries where account_id = a.id and deleted_at is null),
      'checked_date', a.checked_date, 'checked_balance_cents', a.checked_balance_cents, 'checked_by', a.checked_by,
      'balance_at_check_cents', case when a.checked_date is not null then (select coalesce(sum(case direction when 'in' then amount_cents when 'out' then -amount_cents else 0 end), 0)
          from ledger_entries where account_id = a.id and deleted_at is null and entry_date <= a.checked_date) end) order by a.sort, a.id), '[]')
    into accts from ledger_accounts a;
  select coalesce(sum((x->>'balance_cents')::bigint), 0) into cash from jsonb_array_elements(accts) x;
  return jsonb_build_object('cash_cents', cash, 'inventory_cents', (inv->>'cost_cents')::bigint, 'stand_cents', cash + (inv->>'cost_cents')::bigint,
    'accounts', accts,
    'review', (select count(*) from ledger_entries where deleted_at is null and category = 'Needs review'),
    'tags', coalesce((select jsonb_agg(distinct tag order by tag) from ledger_entries where deleted_at is null and tag is not null), '[]'),
    'period', (select jsonb_build_object(
        'income_cents', coalesce(sum(case direction when 'in' then amount_cents else -amount_cents end) filter (where tfd_ledger_kind(category) = 'income'), 0),
        'expense_cents', coalesce(sum(case direction when 'out' then amount_cents else -amount_cents end) filter (where tfd_ledger_kind(category) = 'expense'), 0),
        'owner_in_cents', coalesce(sum(amount_cents) filter (where tfd_ledger_kind(category) = 'owner' and direction = 'in'), 0),
        'owner_out_cents', coalesce(sum(amount_cents) filter (where tfd_ledger_kind(category) = 'owner' and direction = 'out'), 0),
        'transfer_cents', coalesce(sum(amount_cents) filter (where category = 'Transfer' and direction = 'in'), 0),
        'refund_cents', coalesce(sum(amount_cents) filter (where direction = 'track'), 0),
        'refunds', count(*) filter (where direction = 'track'),
        'by_category', coalesce((select jsonb_object_agg(category, t) from (select category,
             sum(case when (direction = 'in') = (tfd_ledger_kind(category) = 'income') then amount_cents else -amount_cents end) t from ledger_entries f
           where f.deleted_at is null and tfd_ledger_kind(f.category) in ('income','expense') and (p_from is null or f.entry_date >= p_from) and (p_to is null or f.entry_date <= p_to)
             and (p_account is null or f.account_id = p_account) and (p_tag is null or f.tag = p_tag) group by category) c), '{}'),
        'by_tag', coalesce((select jsonb_object_agg(tg, jsonb_build_object('in', i, 'out', o)) from (select coalesce(tag, '(no tag)') tg,
             sum(amount_cents) filter (where direction = 'in') i, sum(amount_cents) filter (where direction = 'out') o from ledger_entries f
           where f.deleted_at is null and f.direction <> 'track' and f.category <> 'Transfer' and (p_from is null or f.entry_date >= p_from) and (p_to is null or f.entry_date <= p_to)
             and (p_account is null or f.account_id = p_account) and (p_tag is null or f.tag = p_tag) group by 1) c), '{}'))
      from ledger_entries where deleted_at is null and (p_from is null or entry_date >= p_from) and (p_to is null or entry_date <= p_to)
        and (p_account is null or account_id = p_account) and (p_tag is null or tag = p_tag)),
    'entries', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'date', e.entry_date, 'category', e.category, 'kind', tfd_ledger_kind(e.category),
        'direction', e.direction, 'amount_cents', e.amount_cents, 'description', e.description, 'source', e.source, 'return_id', e.return_id,
        'account_id', e.account_id, 'account', a.name, 'tag', e.tag, 'transfer_id', e.transfer_id,
        'other_account', (select a2.name from ledger_entries e2 join ledger_accounts a2 on a2.id = e2.account_id where e2.transfer_id = e.transfer_id and e2.id <> e.id and e2.deleted_at is null limit 1),
        'by', e.created_by, 'edited_by', e.edited_by, 'file', e.import_file) order by e.entry_date desc, e.id desc)
      from ledger_entries e left join ledger_accounts a on a.id = e.account_id
      where e.deleted_at is null and (p_from is null or e.entry_date >= p_from) and (p_to is null or e.entry_date <= p_to)
        and (p_account is null or e.account_id = p_account) and (p_tag is null or e.tag = p_tag)), '[]'));
end $$;

-- ---------------------------------------------------------------- add / edit one line (or a transfer)
create or replace function tfd_ledger_entry_save(p_id bigint, p_date date, p_account bigint, p_direction text, p_category text, p_amount_cents bigint,
  p_tag text, p_description text, p_other_account bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); e ledger_entries; k text := tfd_ledger_kind(p_category); nid bigint; how text; acct text;
  tg text := nullif(trim(coalesce(p_tag, '')), ''); ds text := nullif(trim(coalesce(p_description, '')), '');
begin
  if k is null or k = 'track' then raise exception 'Pick a category'; end if;
  if p_direction not in ('in','out') then raise exception 'Pick money in or money out'; end if;
  if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'Enter an amount above $0'; end if;
  if p_date is null then raise exception 'Enter a date'; end if;
  select name into acct from ledger_accounts where id = p_account;
  if acct is null then raise exception 'Pick an account'; end if;
  if p_category = 'Owner money in' and p_direction <> 'in' or p_category = 'Owner money out' and p_direction <> 'out' then
    raise exception '% has to be money %', p_category, case when p_category = 'Owner money in' then 'in' else 'out' end; end if;
  if p_id is null then
    insert into ledger_entries (entry_date, category, direction, amount_cents, description, account_id, tag, created_by)
      values (p_date, p_category, p_direction, p_amount_cents, ds, p_account, tg, me.name) returning id into nid;
    if p_category = 'Transfer' then how := tfd_ledger_pair(nid, p_other_account, me.name); end if;
    perform tfd_log(me.name, 'Ledger', 'ledger_add', 'Ledger: ' || case when p_direction = 'in' then '+' else '−' end || tfd_ledger_money(p_amount_cents)
      || ' ' || p_category || ' (' || acct || coalesce(', ' || tg, '') || ')' || coalesce(' ' || ds, '') || ' on ' || p_date, jsonb_build_object('entry', nid, 'transfer', how));
    return jsonb_build_object('ok', true, 'id', nid, 'transfer', how);
  end if;
  select * into e from ledger_entries where id = p_id and deleted_at is null for update;
  if e.id is null then raise exception 'No such entry'; end if;
  if e.source = 'return' then raise exception 'Return lines change by undoing the return'; end if;
  if e.transfer_id is not null and (p_category <> 'Transfer' or p_amount_cents <> e.amount_cents or p_direction <> e.direction or p_account <> e.account_id or p_date <> e.entry_date) then
    raise exception 'This line is half of a transfer. Remove it (both sides go) and add it again to change it'; end if;
  if e.source = 'import' and (p_amount_cents <> e.amount_cents or p_direction <> e.direction or p_account <> e.account_id) then
    raise exception 'Imported lines keep their amount and account (they came from the statement). Change the category or tag, or remove it'; end if;
  update ledger_entries set entry_date = p_date, category = p_category, direction = p_direction, amount_cents = p_amount_cents, description = ds,
    account_id = p_account, tag = tg, edited_by = me.name, edited_at = now() where id = e.id;
  if p_category = 'Transfer' and e.transfer_id is null then how := tfd_ledger_pair(e.id, p_other_account, me.name); end if;
  perform tfd_log(me.name, 'Ledger', 'ledger_edit', 'Ledger entry #' || e.id || ' edited: ' || tfd_ledger_money(e.amount_cents) || ' ' || e.category
    || ' → ' || tfd_ledger_money(p_amount_cents) || ' ' || p_category || coalesce(' (' || tg || ')', ''), jsonb_build_object('entry', e.id, 'before', to_jsonb(e), 'transfer', how));
  return jsonb_build_object('ok', true, 'id', e.id, 'transfer', how);
end $$;

-- old entry point (0021) keeps working: lines go to the Bank account
create or replace function tfd_ledger_save(p_id bigint, p_date date, p_category text, p_amount_cents bigint, p_description text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare dir text := tfd_ledger_dir(p_category);
begin
  if dir is null or dir = 'track' then raise exception 'Pick a category'; end if;
  return tfd_ledger_entry_save(p_id, p_date, (select id from ledger_accounts where name = 'Bank'), dir, p_category, p_amount_cents, null, p_description, null);
end $$;

-- remove: a transfer goes as a pair
create or replace function tfd_ledger_delete(p_id bigint, p_reason text) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); e ledger_entries; n int;
begin
  select * into e from ledger_entries where id = p_id and deleted_at is null for update;
  if e.id is null then raise exception 'No such entry'; end if;
  if e.source = 'return' then raise exception 'Return lines go away by undoing the return'; end if;
  if trim(coalesce(p_reason, '')) = '' then raise exception 'A reason is required'; end if;
  update ledger_entries set deleted_at = now(), deleted_by = me.name, deleted_reason = trim(p_reason)
   where deleted_at is null and (id = e.id or (e.transfer_id is not null and transfer_id = e.transfer_id));
  get diagnostics n = row_count;
  perform tfd_log(me.name, 'Ledger', 'ledger_delete', 'Ledger entry removed: ' || tfd_ledger_money(e.amount_cents) || ' ' || e.category || ' on ' || e.entry_date
    || case when n > 1 then ' (both sides of the transfer)' else '' end, jsonb_build_object('entry', e.id, 'removed', n), p_reason);
  return jsonb_build_object('ok', true, 'removed', n);
end $$;

-- ---------------------------------------------------------------- import a statement (bank, card, Whatnot ledger CSV)
-- p_rows: [{date, amount_cents (signed: + = into this account), description, key, category?, tag?, transfer_to?}] — the website parses the CSV.
-- A row with no category gets the first matching tag rule, else "Needs review" (never guessed). Same key in this account = skipped (no double import).
create or replace function tfd_ledger_import(p_account bigint, p_file text, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); r jsonb; acct ledger_accounts; ru ledger_rules; amt bigint; dir text; cat text; tg text; xfer bigint;
  nid bigint; added int := 0; skipped int := 0; review int := 0; matched int := 0; created int := 0; adopted int := 0; how text; ds text; ky text; d date; ex bigint;
begin
  select * into acct from ledger_accounts where id = p_account;
  if acct.id is null then raise exception 'Pick an account'; end if;
  if jsonb_typeof(p_rows) <> 'array' or jsonb_array_length(p_rows) = 0 then raise exception 'Nothing to import'; end if;
  for r in select * from jsonb_array_elements(p_rows) loop
    begin d := (r->>'date')::date; exception when others then raise exception 'Row with a date that isn''t a date: %', r->>'date'; end;
    amt := (r->>'amount_cents')::bigint; ky := nullif(r->>'key', ''); ds := nullif(trim(coalesce(r->>'description', '')), '');
    if d is null or amt is null or ky is null then raise exception 'Each row needs a date, an amount and a key'; end if;
    if amt = 0 then skipped := skipped + 1; continue; end if;
    if exists (select 1 from ledger_entries where account_id = p_account and import_key = ky) then skipped := skipped + 1; continue; end if;
    dir := case when amt > 0 then 'in' else 'out' end; amt := abs(amt);
    cat := nullif(r->>'category', ''); tg := nullif(trim(coalesce(r->>'tag', '')), ''); xfer := nullif(r->>'transfer_to', '')::bigint;
    if cat is null and xfer is null then
      ru := tfd_ledger_rule_for(p_account, ds);
      if ru.id is not null then cat := ru.category; xfer := ru.transfer_account_id; tg := coalesce(tg, ru.tag); end if;
    end if;
    if xfer is not null then cat := 'Transfer'; end if;
    cat := coalesce(cat, 'Needs review');
    if tfd_ledger_kind(cat) is null or cat = 'Refund' then raise exception 'Unknown category: %', cat; end if;
    -- this side may already exist, made automatically when the other account's statement came in first
    if cat = 'Transfer' then
      select id into ex from ledger_entries where account_id = p_account and deleted_at is null and source = 'auto' and import_key is null
        and category = 'Transfer' and amount_cents = amt and direction = dir and abs(entry_date - d) <= 7 order by abs(entry_date - d), id limit 1 for update;
      if ex is not null then
        update ledger_entries set import_key = ky, import_file = p_file, source = 'import', entry_date = d, description = coalesce(ds, description), tag = coalesce(tag, tg) where id = ex;
        adopted := adopted + 1; added := added + 1; continue;
      end if;
    end if;
    insert into ledger_entries (entry_date, category, direction, amount_cents, description, source, account_id, tag, import_key, import_file, created_by)
      values (d, cat, dir, amt, ds, 'import', p_account, tg, ky, p_file, me.name) returning id into nid;
    added := added + 1;
    if cat = 'Needs review' then review := review + 1; end if;
    if cat = 'Transfer' then how := tfd_ledger_pair(nid, xfer, me.name); if how = 'matched' then matched := matched + 1; else created := created + 1; end if; end if;
  end loop;
  perform tfd_log(me.name, 'Ledger', 'ledger_import', 'Ledger import into ' || acct.name || coalesce(' from ' || p_file, '') || ': ' || added || ' added, ' || skipped || ' already there, '
    || review || ' need review', jsonb_build_object('account', acct.id, 'added', added, 'skipped', skipped, 'review', review, 'paired', matched + adopted, 'created', created));
  return jsonb_build_object('added', added, 'skipped', skipped, 'review', review, 'paired', matched + adopted, 'created', created);
end $$;

-- ---------------------------------------------------------------- tag rules
create or replace function tfd_ledger_rules() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_require('admin');
begin
  return jsonb_build_object('rules', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'match', r.match_text, 'account_id', r.account_id, 'account', a.name,
      'tag', r.tag, 'category', r.category, 'transfer_account_id', r.transfer_account_id, 'transfer_account', t.name) order by r.match_text)
    from ledger_rules r left join ledger_accounts a on a.id = r.account_id left join ledger_accounts t on t.id = r.transfer_account_id), '[]'),
    'accounts', (select jsonb_agg(jsonb_build_object('id', id, 'name', name, 'kind', kind) order by sort, id) from ledger_accounts));
end $$;

-- save a rule, then apply it to lines still marked "Needs review"
create or replace function tfd_ledger_rule_save(p_id bigint, p_match text, p_account bigint, p_tag text, p_category text, p_transfer_account bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); m text := trim(coalesce(p_match, '')); nid bigint; e ledger_entries; n int := 0; ru ledger_rules;
  cat text := nullif(p_category, ''); tg text := nullif(trim(coalesce(p_tag, '')), '');
begin
  if length(m) < 3 then raise exception 'Type at least 3 letters to match (e.g. GUSTO)'; end if;
  if p_transfer_account is not null then cat := null;
  elsif cat is null or tfd_ledger_kind(cat) is null or cat in ('Refund','Transfer') then raise exception 'Pick a category, or the account it''s a transfer with'; end if;
  if p_transfer_account is not null and p_transfer_account = p_account then raise exception 'A transfer goes between two different accounts'; end if;
  if p_id is null then
    insert into ledger_rules (match_text, account_id, tag, category, transfer_account_id, created_by) values (m, p_account, tg, cat, p_transfer_account, me.name) returning id into nid;
  else
    update ledger_rules set match_text = m, account_id = p_account, tag = tg, category = cat, transfer_account_id = p_transfer_account where id = p_id returning id into nid;
    if nid is null then raise exception 'No such rule'; end if;
  end if;
  for e in select * from ledger_entries where deleted_at is null and category = 'Needs review' and transfer_id is null order by id for update loop
    ru := tfd_ledger_rule_for(e.account_id, e.description);
    if ru.id = nid then
      update ledger_entries set category = coalesce(ru.category, 'Transfer'), tag = coalesce(tag, ru.tag), edited_by = me.name, edited_at = now() where id = e.id;
      if ru.transfer_account_id is not null then perform tfd_ledger_pair(e.id, ru.transfer_account_id, me.name); end if;
      n := n + 1;
    end if;
  end loop;
  perform tfd_log(me.name, 'Ledger', 'ledger_rule', 'Tag rule "' || m || '" → ' || coalesce(tg, '(no tag)') || ', ' || coalesce(cat, 'Transfer') || ' (' || n || ' line(s) updated)',
    jsonb_build_object('rule', nid, 'applied', n));
  return jsonb_build_object('ok', true, 'id', nid, 'applied', n);
end $$;

create or replace function tfd_ledger_rule_delete(p_id bigint) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); r ledger_rules;
begin
  delete from ledger_rules where id = p_id returning * into r;
  if r.id is null then raise exception 'No such rule'; end if;
  perform tfd_log(me.name, 'Ledger', 'ledger_rule', 'Tag rule "' || r.match_text || '" removed', jsonb_build_object('rule', r.id));
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- balance check (does the app match the real statement?)
create or replace function tfd_ledger_check(p_account bigint, p_date date, p_balance_cents bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); a ledger_accounts; app bigint;
begin
  if p_date is null or p_balance_cents is null then raise exception 'Enter the date and the balance from the statement'; end if;
  update ledger_accounts set checked_date = p_date, checked_balance_cents = p_balance_cents, checked_by = me.name, checked_at = now() where id = p_account returning * into a;
  if a.id is null then raise exception 'No such account'; end if;
  select coalesce(sum(case direction when 'in' then amount_cents when 'out' then -amount_cents else 0 end), 0) into app
    from ledger_entries where account_id = a.id and deleted_at is null and entry_date <= p_date;
  perform tfd_log(me.name, 'Ledger', 'ledger_check', a.name || ' balance check on ' || p_date || ': statement ' || tfd_ledger_money(p_balance_cents)
    || ', app ' || tfd_ledger_money(app) || case when app = p_balance_cents then ' (match)' else ' (off by ' || tfd_ledger_money(abs(p_balance_cents - app)) || ')' end,
    jsonb_build_object('account', a.id, 'statement', p_balance_cents, 'app', app));
  return jsonb_build_object('app_cents', app, 'statement_cents', p_balance_cents, 'diff_cents', p_balance_cents - app);
end $$;

revoke execute on function tfd_ledger_kind(text), tfd_ledger_money(bigint), tfd_ledger_pair(bigint, bigint, text), tfd_ledger_rule_for(bigint, text) from public, anon, authenticated;
revoke execute on function tfd_ledger_view(date, date, bigint, text), tfd_ledger_entry_save(bigint, date, bigint, text, text, bigint, text, text, bigint),
  tfd_ledger_delete(bigint, text), tfd_ledger_import(bigint, text, jsonb), tfd_ledger_rules(), tfd_ledger_rule_save(bigint, text, bigint, text, text, bigint),
  tfd_ledger_rule_delete(bigint), tfd_ledger_check(bigint, date, bigint) from public, anon;
grant execute on function tfd_ledger_view(date, date, bigint, text), tfd_ledger_entry_save(bigint, date, bigint, text, text, bigint, text, text, bigint),
  tfd_ledger_delete(bigint, text), tfd_ledger_import(bigint, text, jsonb), tfd_ledger_rules(), tfd_ledger_rule_save(bigint, text, bigint, text, text, bigint),
  tfd_ledger_rule_delete(bigint), tfd_ledger_check(bigint, date, bigint) to authenticated;
