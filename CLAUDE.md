# CLAUDE.md — The Frame Drop (TFD) ops app

Read this whole file before any work. It is the handoff from the original build chat (Oct–Dec 2026).
The two docs below are the **source of truth** and win over anything here if they disagree:

- **TFD Build Spec** (what the app does): https://claude.ai/artifact/7AXqtvaAkTGe2qczVGLxLS
- **TFD Claude Operator Manual** (how Claude runs it day to day): https://claude.ai/artifact/8xry59f1ZhpQumosY9gGy8

Keep both docs updated when behavior changes (add a row to the Build Spec's Decisions log).

---

## 1. Who you're working for and how

Kenny is co-owner of TheFrameDrop (TFD) with his partner Oshri. TFD sells designer sunglasses through live
"random pull" shows on **TikTok Shop** and **Whatnot** (eBay Live planned). Kenny runs ops and the business
side; a hired streamer (Miriam) runs shows; a packer handles fulfillment. Claude is his backend assistant
and developer: builds the app AND does the admin work in it.

**Hard rules (Kenny's words, non-negotiable):**
- **Never guess.** If data doesn't match or a rule doesn't cover the case, stop and ask.
- **Confirm before anything irreversible** or that changes inventory, money or pay — say exactly what will change.
- Short replies. Concrete numbers, tables, and direct "what would you do in my spot" advice.
- **TFD is its own business.** Never mix it with Beauty Benders (Kenny's day job) data. Never mention KDAR —
  it has nothing to do with TFD.
- Never edit original files Kenny sends; work on a copy.
- Never ask for or paste secrets (API keys, tokens, passwords) in chat. Kenny puts secrets into
  Supabase/Netlify himself.
- Kenny isn't a developer. Explain in plain words; no jargon dumps.

## 2. Business rules (the math)

- **Cost** = only what was paid to the wholesaler per unit. COGS uses **FIFO**.
- **TikTok fee** = 6% of (sale price + customer-paid shipping). TikTok fee is on the full item price before
  TikTok's own platform discount.
- **Whatnot fee** = set in app Settings → Platforms & fees (live now: 4.9% of sale + $0.30 per order, 0% on
  shipping). Whatnot buyers always pay shipping. Whatnot coupons don't come out of TFD's pocket.
- **Streamer commission** = 1% of (sale − platform fee). Default streamer pay $30/hr + 1%. Packer default $16/hr.
- **Item profit** = sale − platform fee − commission − cost.
- **Floor** = lowest sale price where item profit ≥ 10% of cost. Streamer sees floor, **never cost**.
- **Returns** = full refunds; the platform gives its fee back; returns **never** change commission or pay.
- Cancellations settle when a show is finalized. Shipping/packaging excluded from show profit (tracked separately).
- Money is stored in **cents**, rates in **basis points**, times shown in **Eastern**.
- On screen, money and counts get thousands commas (Kenny, Dec 25): use `money()` / `n0()` (and `logTxt()` for sentences the database wrote). Never on SKUs, UPCs, order or invoice #s, input boxes, CSVs or anything sent to the database.

**Terms:** Order = one unit sold. Package = everything one buyer gets from one show under one tracking #.
Part = batch within a show (Part 1, Part 2…), pull #s restart at 1 each Part. Lot = one inventory shipment
received (Kenny says "lot", never "receipt"). SKU = 6 digits, numeric, starts at 100001; one SKU = one
model + color + size. "Live mapping" = a virtual sticker: each pull gets Part + pull #, orders match to pulls by
that number only (never by time).

## 3. Architecture

| Part | Where | Notes |
|---|---|---|
| Website `public/` | Netlify, **auto-deploys on push to `main`** | Vanilla JS: app.js, inventory.js, shows.js, showimport.js, dashboard.js, fulfillment.js, payroll.js, ledger.js |
| Server functions `netlify/functions/` | Netlify | Creating logins / passwords (uses the service key) |
| Edge Functions `supabase/functions/` | Supabase (Kenny pastes them in Dashboard → Edge Functions; the MCP can't deploy from a thread) | `ai-operator`: the AI operator chat (Claude Opus 5.5, secret `ANTHROPIC_API_KEY`); `whatnot-probe`. (`ai-lot-reader` was retired Dec 25.) |
| Database `supabase/migrations/` | Supabase project **`exnrypmhuphuwfmdrtdz`** (free plan; Pro coming) | All data + every rule |

- Live site: https://theframedropops.netlify.app · Repo: `kennyzafrani/tfd-app` (private).
- **Every table has RLS on and no policies.** The website only calls `tfd_*` **security-definer** functions,
  each starting with `tfd_require(...)` (role check) and logging to the Activity Log.
- Roles: admin, streamer, packer, plus `claude` (treated as admin). Claude user sub:
  `00000000-0000-4000-8000-00000000c1de`.
- Live DB has **pg-safeupdate**: any `UPDATE`/`DELETE` needs a `WHERE` (use `where true` for all rows).
- Platform stock (0018): `stock_alloc` ledger per SKU/platform; Unassigned = on_hand − Whatnot − TikTok.
  Shows have `stock_mode` 'platform' | 'all'. Helpers: `tfd_show_avail`, `tfd_bucket`, `tfd_held_on`.
- **No inventory lists** (removed Dec 25, Kenny): a show runs what's assigned to its platform; to keep a product off, move it to
  Unassigned. "All inventory" shows still run everything, Unassigned too. The `inv_lists` table and `tfd_list*` functions stay in the
  database unused (always pass `p_list_id` null).
- Product names are automatic: "Brand - Model (Color name, Size mm)" (0019).
- Returns + Ledger (0021, 0032): `returns`, `ledger_entries` (in/out/track) per account with source tags; Cash = all accounts; Whatnot payouts are transfers.

### Migrations (all live through 0040; 0041 speed waits for Kenny to run it)
0001 phase1 · 0002 inventory · 0003 lots · 0004–0006 · 0007 shows · 0008 show flow · 0009 show import ·
0010–0012 matching/dashboard · 0013–0014 fulfillment · 0015 payroll · 0016 pack bulk / inventory value ·
0017 lot column edit · 0018 platform stock · 0019 product names · 0020 net revenue · 0021 returns + ledger ·
**0022 Whatnot launch** (Framedrop Bundles, Whatnot listings shows, export = Whatnot share) ·
**0023 category weight** (`category_weights`; blank lot weight = category default; Settings → Inventory) ·
**0024 receiving substitutions** (`receipt_lines.not_on_invoice`, cost pending = null layer cost, blocked from shows until `tfd_lot_cost_set`) ·
0025 unconfirm takes lot units off platforms · 0026 duplicate invoice warning ·
**0027 split while live** (adds/moves/Update allowed mid-show; held units never move; lowering below a live Whatnot listing's export needs `p_confirm`) ·
0028 puts back the lot cost-pending flag (0026 had dropped it; "Enter cost" button missing) ·
**0029 extra units + moves** ("Extra units go to" Whatnot/TikTok/Unassigned: setting `stock_extra`, per lot `receipts.extra_to`, per Update `p_extra_to`; nothing lands in Unassigned unless chosen; `tfd_split_move` bulk moves all / N / % / a lot's units; Platforms filters by lot/supplier/brand) ·
**0030 lot send-to + brand rules** (`receipts.split_whatnot_pct/split_tiktok_pct` = "Send this lot to"; `split_rules` per brand; precedence lot > brand rule > saved split; Update `p_rules`) ·
**0031 bug-hunt fixes** (unconfirm trims platforms after layers are gone; `tfd_show` hides totals/ad spend from non-admins; $0 returns skip the ledger line; restocked return → platform it sold on, adjust-in → "Extra units go to"; brand rules match via `tfd_brand_key` (ignores case/spaces/punctuation); anon revoked on 0016–0021 functions; Dashboard Net profit subtracts returns: refund − fee back − cost if restocked) ·
**0032 ledger accounts + tags** (`ledger_accounts` Bank / Whatnot balance / Business card; entries get `account_id`, `tag`, `transfer_id`, `import_key`; a payout = Transfer pair, never income; `ledger_rules` tag rules, unknown lines = "Needs review"; `tfd_ledger_view`, `tfd_ledger_entry_save`, `tfd_ledger_import`, `tfd_ledger_rule_*`, `tfd_ledger_check`; old `tfd_ledger_save` → Bank) ·
**Ledger page simplified (Dec 25, front end only, Kenny found it confusing):** three numbers (You have / Came in / Went out), + Add expense, + Add money in, the list. Moves, returns, import, auto-sort rules (= tag rules), **Set starting balance** and export are under More; accounts, filters and totals under More details. Screen words differ from the database: tag = "label", Transfer = "Moved between accounts" (listed once), Needs review = "Not sorted yet", Opening balance = "Starting balance", Shipping & supplies = "Packing & shipping supplies" (`LCAT_LABEL` in ledger.js) ·
0033 small fixes (unconfirm keeps SKU matches so reconfirm needs no Match; **Change cost** on a not-on-invoice row via `tfd_lot_cost_set` with a reason, only while no unit has left; Undo last skips closed-bundle frames).
**0034 AI receiving rules** (setting `ai_receiving` {rules:[]}; Settings → Inventory; the chat sends them with its first message) ·
**0035 lot defaults** (setting `lot_defaults`; `tfd_lot_fill` fills blank cells on NEW draft rows in `tfd_receipt_create` / `tfd_receipt_line_save`; every field except UPC, received qty, unit cost — Kenny's choice; blank supplier = default supplier). **0036 big lots** (indexes on `receipt_lines` by receipt + products; `authenticated` statement_timeout 30s; tfd_ident/tfd_full_ident call `public.` functions because **live is Postgres 17**, which builds indexes with a locked search_path — local tests are PG16, test_0036 simulates it). **0037 same model, several colors** (`tfd_receipt_confirm` checks every row once BEFORE making SKUs; it used to stop at the 2nd color of a new model with "still needs Match or New"). **0038 supplier after confirm** (`tfd_lot_header`: supplier + invoice # stay editable on a confirmed lot, logged; date locked). **0039 activity log lines** (`tfd_activity` with `grouped:true` → one line per action: same transaction, or 5+ of the same item-by-item action by one person with gaps under 10 min; `group:<key>` lists its entries; money/pay/settings never fold over time; a new item-by-item action needs its wording in `tfd_activity_noun`). **0040 deleted lots leave no memory** (`tfd_lot_delete` / `tfd_receipt_discard`: every lot in the call is cleaned up together; products only those lots used go with their UPC, costs, stock_alloc, moves; drafts matched to them turn New again; adjusted-out units don't block, sold or show-held units do; a product another confirmed lot has stays, minus the deleted lot's UPC and catalog edits. SKU numbers stay retired; Versions + the Activity Log line stay. A new table that references `products` must be cleaned up here too). **0041 speed** (indexes on `(sku::text)`, because SKUs are char(6) and the functions look them up as text; `tfd_sku_facts` = every SKU's numbers in one pass, used by `tfd_stock`, `tfd_split_data`, `tfd_bins`, `tfd_whatnot_export`, `tfd_show_catalog`, `tfd_pick_list`; Dashboard filters dates before pricing. A page function over many SKUs must use `tfd_sku_facts`, never `tfd_on_hand(p.sku)` etc. per row; if `tfd_split_row` or `tfd_scard` changes, change `tfd_split_data` / `tfd_show_catalog` too, `test_0041` compares them). Front end: long tables use `growTable` (app.js), a page already opened shows its last copy while loading (`keepShow`; never add scan screens or forms to `KEEP_OK`), website settings are remembered in the browser. Speed test: `bash supabase/test/perf.sh` (5,000 SKUs, 60,000 orders), then `perf.sh pages`. Big-lot receiving chat: the page loads spreadsheets itself (any size), the AI only sends changes (set/add/remove by row #, `more` → auto-continue), row/unit check sheet → chat → draft; `e2e_big` (1,500 rows). Front end: `rpc()` disables the clicked button until the answer, and a repeat click on a button that just started a save is ignored for 0.8 s (`e2e_dbl` tests it).

## 4. How changes ship (follow exactly)

1. Write the migration `supabase/migrations/00NN_name.sql` + a test `supabase/test/test_00NN.sql`.
2. Run the local tests (section 5). All must pass.
3. **DB changes that need approval** (new tables/columns, anything touching data): give Kenny a `.sql` file
   named `TFD-update-00NN-name.sql` wrapped in `begin; … commit;`. He pastes it in **Supabase → SQL Editor →
   New query → Run** and replies "success". Pure `create or replace function` fixes and permission
   tightening may be applied directly (Supabase MCP `apply_migration`) — say so after.
4. **Never push front-end code before its DB update is live.** Work on a branch until then.
5. After Kenny runs it: **verify on the live DB** as the Claude user inside a transaction that is rolled back
   (see below), check grants (`anon` must not execute `tfd_*`; new functions need
   `revoke … from public, anon; grant … to authenticated`), then **reset sequences** your test bumped.
6. Merge to `main` and push (Netlify deploys in ~1 min). Update the Build Spec / Operator Manual.
7. Commit messages end with a `Co-Authored-By` line for Claude.

**Live rolled-back test pattern** (Supabase MCP `execute_sql`):
```sql
begin;
select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-00000000c1de","role":"authenticated"}',true);
-- call tfd_* functions; collect results in a temp table; select it
rollback;
```
`authenticated` can't select tables directly; run as the MCP role with the claims set, or `reset role` to read.
Afterward reset sequences to `max(id)` (or 1 if empty) — Kenny wants clean ids.

## 5. Tests (`supabase/test/`)

- `pg.sh` starts a private Postgres 16 (socket `/home/postgres`, port 5499). Adjust paths if your
  environment differs.
- `bash supabase/test/run_db.sh` → fresh DB, every migration in order with its phase test, then a
  safe-update lint. Must print **ALL DATABASE TESTS PASSED**.
- `bash supabase/test/run_e2e.sh` → Playwright browser tests against `test/fake_supabase.js` on :8899:
  `e2e_lots e2e e2e_import e2e_pack e2e_pay e2e_plat e2e_ledger e2e_whatnot e2e_weight e2e_subst e2e_extra e2e_dbl e2e_ai e2e_big e2e_op e2e_skuplat e2e_speed`. Must print **ALL BROWSER TESTS PASSED**.
- `headers.json` holds the real TikTok (63) and Whatnot (22) CSV header rows (headers only, no data).
- Tests use synthetic data only. Beauty Benders sample files were format reference only — never use BB data.

## 6. Operating the app for Kenny (admin work)

Kenny chose "workflow manual + functions": Claude does admin work by calling `tfd_*` functions as the Claude
user. Full steps are in the Operator Manual. Summary:
- **Receiving a lot:** from the receiver's template + supplier invoice → `tfd_receipt_create` →
  `tfd_receipt_confirm`. Flag every invoiced vs received difference.
- **Platform split:** `tfd_split_update` / `tfd_split_move`. Extra units go where Settings → Inventory says (or the lot's own choice). Per product: Inventory → Stock shows Whatnot / TikTok / Unassigned with a **Move** button on each row, and the product page has the same **Platforms** box (`platBox`, uses `tfd_split_set`).
- **Create shows** (live mapping, or "Whatnot listings" on Whatnot), reply with link + rates + inventory choice.
- **After a show:** import TikTok "To Ship" or Whatnot show report, enter show start/end, hours, ad spend;
  fix obvious matches; anything unclear → Kenny; send the review; **finalize only when Kenny says "finalize"**.
- Returns, payroll, ledger entries per the manual.

## 7. Current state (Dec 12, 2026)

- Live DB is essentially empty: no products/lots yet; 2 deleted empty test shows; staff: Miriam (streamer).
  Lot photo is not required (Kenny turned it off).
- **First shipment arrives within ~7 days (by ~Dec 19).** The app must be ready.
- Whatnot launch is live (0022 + front end): Whatnot listings shows (scan = look-up only; sales matched by
  SKU from the CSV), **Framedrop Bundles** (Start bundle → scan frames → Close bundle; listed on Whatnot as
  "Framedrop Bundle #N"; one sale against **combined cost and combined floor**; sale divided across frames by
  cost behind the scenes; **retail price is never used in the math**), giveaway buttons removed, Whatnot
  export capped at Whatnot's share. TikTok = live mapping only (listed type hidden on TikTok).
- Scheduled tasks exist: "TFD daily morning check" (7:36am ET, read-only), plus Kenny's "TheFrameDrop health
  check" (weekly), "Morning brief", "Heartbeat".

## 8. Next up (Kenny's priority order)

1. **Whatnot API sync — built alongside the CSV.** Day 1 runs on CSV. For the first 2–3 shows the app pulls
   orders from the API *and* Kenny imports the CSV; compare; switch CSV off once they match.
   - Kenny is creating a Whatnot personal access token and storing it himself as Supabase Edge Function
     secret `WHATNOT_TOKEN`. Find out which scopes it has (read orders/shows; write products/inventory/
     lineup). Whatnot Seller API is beta: products, inventory, merchandising (show lineup), orders (have
     show_id, subtotal/shipping/tax/total/discount), shipments, shows (read), webhooks (orders.*, shows.*,
     merchandising.*, shipments.*, products.*), signed, at-least-once delivery. Buyer data needs approval.
   - With write access: app pushes quantity changes to Whatnot (removing stock in the app should reduce
     Whatnot). Today with CSV it does NOT — Whatnot keeps the old quantity until re-export.
   - **Live P&L** on Whatnot shows, **admins only**, once the API is in.
2. **Rebalance tool.** Channels = Whatnot / TikTok / (eBay later). Set targets by % (33/33/33, 75/12.5/12.5)
   or by brand; preview per SKU; confirm; every move logged; Whatnot qty pushed via API. Allowed while live:
   held/sold units never move; lowering a live platform's qty happens before handing units over. TikTok
   share is internal only (stock is never uploaded to TikTok). Kenny goes live on one channel at a time for now.
3. **AI features** (Kenny will create an Anthropic API key later and store it himself; budget < $50/mo is fine):
   **Built Dec 24: receiving chat** (New lot → "Receive with AI": attach the receiver count sheet
   `public/TFD-Receiver-Count.xlsx` (Brand, Model / Name, UPC as text, Received Qty, Unit Cost) and/or invoice
   (PDF/photos/Excel/CSV; .xlsx read in the browser), talk, rows update each turn → "Create draft lot" via
   `tfd_receipt_create`. Edge Function `ai-lot-reader` is stateless: the page resends the conversation (Claude's
   earlier answers unchanged) each turn; saves nothing itself; admins only; Kenny's cap $100/mo in the Claude
   Console; plan doc https://claude.ai/artifact/XEjDGTwvsMfAPJqRpWaJhh).
   **Built Dec 25: AI operator** (Kenny: one chat bottom-left under the tabs that does ANY task). `public/operator.js` (panel + loop),
   `operator_tools.js` (every tfd_* the site calls, kind look/draft/change + hints), `operator_args.js` (GENERATED by
   `supabase/test/gen_operator_args.sh` — rerun after every migration). Edge Function `ai-operator` only calls Claude (tools + guide
   come from the page); the PAGE runs each tool with the admin's own login; change tools wait for a Confirm card. `e2e_op` fails if a
   tfd_* used by the site is missing from operator_tools.js or operator_args.js is stale. Receiving happens in the operator chat: `lot_load` (page reads the sheet with aiSheet; AI sees a summary + rows needing a look) → `lot_edit`/`lot_rows` → `lot_create` → `tfd_receipt_confirm` Confirm card. PDFs/photos: the AI reads them and uses `lot_edit add`. Settings → Inventory "AI operator rules" (setting key still `ai_receiving`) go into the operator's instructions once per chat. The New lot "Receive with AI" window and Edge Function `ai-lot-reader` were removed Dec 25.
   (1) in-app help assistant that knows the manual/spec — **role-scoped: streamer's assistant never sees cost
   or pay**; (2) invoice reader (PDF/photo → receiving rows; receiver still counts); (3) "ask your numbers" for
   admins; (4) post-import show recap; (5) supplier claim email draft; (6) listing text. **No AI images ever** —
   images come from the invoice or are looked up and uploaded by hand.

### Agreed rules not built yet
- (Built in 0024.) **Receiving substitutions:** wrong item received → invoiced line gets received 0
  (short), added row ticked **Not on invoice** with cost blank = **cost pending** (never assume the invoiced
  line's price). Kenny decided (Dec 12): this is the ONLY exception to "cost is a must"; a cost-pending SKU is
  **blocked from shows** (scan/bundle/buyer's choice refused, left out of Whatnot export, no floor shown) and
  its units can't leave stock (sale or adjustment) until cost is entered via **Enter cost** on the lot
  (`tfd_lot_cost_set`, $0 allowed). Pending = `cost_layers.unit_cost_cents is null` (guard trigger: only on a
  not-on-invoice lot row). Same product on the invoice and extra → row status `twin`, same SKU.
- **Whatnot giveaway cards:** bought in the Whatnot app, live in Whatnot's giveaway inventory, never TFD stock.
  Each card given away = that show's marketing spend (like ad spend); no commission effect. Don't build the
  matching until Kenny sends a real show report containing one.
- **Samples:** every SKU has a sample on set; the last unit (the sample) is sold; sold-out samples go to a
  sold-out box → packing room; new stock shelved alphabetically. **No showroom feature** (Kenny rejected it).
- Later/maybe: speed test with a large fake dataset (indexes, pagination, date-range defaults); Supabase Pro;
  TikTok label scanner text; eBay Live platform; move repo/DB into a TFD organization once the partnership
  is settled.

## 9. Gotchas learned the hard way

- psql: `\gset` must end its line; don't put more commands after it on the same line.
- `raise` messages need `%%` for a literal percent.
- In test SQL, compute ids under `reset role` with `\gset` before `set role authenticated`.
- The Whatnot product_name "#N" at the end → pull_no; listed shows match by `file_sku`; bundle lines
  ("Framedrop Bundle #N") match bundle N.
- Bundle order lines can't be unmatched one by one (guard in `tfd_order_resolve`): remove CSV, fix, re-import.
