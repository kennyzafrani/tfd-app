-- 0034: Kenny's standing rules for the AI receiving chat (Dec 24 2026).
-- A plain list of sentences, kept like any other setting (Settings → Inventory → "AI receiving rules"):
-- saved through tfd_set_setting (admins only), every change in Settings history + the Activity Log.
-- The receiving chat reads the list when it opens and gives it to the AI with the first message.
-- No new functions; data only.
insert into setting_defaults (key, label, value) values ('ai_receiving', 'AI receiving rules', '{"rules":[]}')
  on conflict (key) do nothing;
insert into settings_history (key, value, effective_from, set_by, reason)
  select 'ai_receiving', '{"rules":[]}', '2000-01-01', 'system', 'default'
  where not exists (select 1 from settings_history where key = 'ai_receiving');
