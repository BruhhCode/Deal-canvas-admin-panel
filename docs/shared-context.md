# DealsCanvas — shared DB & API contract (site ⇄ admin)

**This file must stay byte-identical in both repos:**
- `deal canvas codebase` (public site) — `docs/shared-context.md`
- `Deal canvas admin panel` (admin dashboard) — `docs/shared-context.md`

They are two independent repos/apps that read and write **the same Supabase
project**. Neither repo can see the other's code, so this file is the only
ground truth both Claude sessions share. **Whenever you change a table
column, a policy, the realtime publication, or any cross-repo assumption below,
update this file in both repos in the same sitting** — drift here is exactly
what caused real bugs before (see "History" at the bottom).

## The two apps

| | `deal canvas codebase` | `Deal canvas admin panel` |
|---|---|---|
| Purpose | Public storefront (search, compare prices, deals, coupons, sales calendar) | Internal CRUD dashboard for the catalog |
| Framework | TanStack Start, file routes in `src/routes/` | TanStack Start (separate app/repo), routes in `src/routes/admin/*` |
| Auth | None (public) | Real Supabase Auth (`supabase.auth.signInWithPassword`, see `src/lib/auth.ts`) — login screen at `/login` |
| Reads Supabase via | `src/lib/supabase.ts` (anon key) + `src/lib/live-catalog.ts` (realtime → mutates static in-memory arrays) | `src/lib/data.ts` (anon key, `useSyncExternalStore`-based store, full CRUD helpers) |
| Legacy admin route | `src/routes/admin.tsx` — a lightweight, older, *read-mostly* dashboard baked into the site itself (edits price/availability directly). **The admin panel repo is the actively developed one; treat the in-site `/admin` route as legacy** and prefer changing the admin panel repo unless told otherwise. | — |

Both apps use the **same Supabase project** (URL + anon key in each repo's
`.env`, never committed — see `.env.example` in each repo). The **service-role
key** exists only in the site repo's `.env`, used only by
`scripts/seed-supabase.ts`, and must never be exposed to any browser bundle
in either app.

## Pricing contract — legacy base unit (do not skip this)

`offers.price`, `offers.original_price`, `deals.price`, `deals.original_price`
are stored in a **legacy base unit**, not real USD:

```
BASE_TO_USD = 1 / 83
usd = base * BASE_TO_USD
base = usd / BASE_TO_USD
```

- Site: `src/lib/currency.tsx` — `toUsd()`, `fromUsd()`, `formatUsd()`, plus the `useCurrency()` multi-currency context.
- Admin panel: `src/lib/currency.ts` — same `toUsd()`/`fromUsd()` pair, USD-only `useCurrency()`.

**Every read or write of a price column in either repo must go through these
conversions.** A raw `.price`/`.original_price` value is never real USD —
treating it as one makes prices ~83x off on whichever surface forgot the
conversion.

## Product identity: `slug`, not `id`

`products.slug` is the **primary key** (not a separate `id` column — the
scraped/imported catalog's original `id` values, e.g. `"PI-0081"`, were
reused across unrelated products and are not globally unique; they're kept
only as `products.source_id`, a plain non-unique text column, for traceability
back to the original import).

- `offers.product_slug` (not `product_id`) is the FK into `products.slug`, `on delete cascade`.
- The admin panel's `updateProduct()` (`src/lib/data.ts`) has to delete-then-reinsert a product's offers when renaming its slug, since there's no `on update cascade` — see that function's comment before changing this flow.

## Tables (current shape — source of truth is Supabase itself; this is a snapshot)

### `brands`
`slug` (PK, text) · `name` · `description` · `category` · `network` · `featured` (bool) · `logo_url` (nullable — our own Supabase Storage URL, `brand-logos` bucket; see "Image & logo storage") · `logo_source_url` (nullable — original hotlinked URL, kept for re-processing) · `updated_at` (added via `scripts/add-brand-store-updated-at.sql` — the admin panel's createBrand/updateBrand always wrote this column, but it didn't exist live until this ran, which threw "Could not find the 'updated_at' column of 'brands' in the schema cache" on every brand edit)

### `stores`
`slug` (PK, text) · `name` · `description` · `network` · `domain` · `campaign` · `store_id` · `sub_id` · `ships_to` · `store_wide_offer` (nullable) · `featured` (bool) · `sponsored` (bool) · `logo_url` (nullable — same `brand-logos` bucket, `stores/` prefix) · `logo_source_url` (nullable) · `updated_at` (same fix/history as `brands.updated_at` above)

### `products`
`slug` (PK, text) · `source_id` · `name` · `brand` (FK → `brands.slug`) · `category` · `subcategory` · `gender` · `description` · `image` · `images` (jsonb array) · `colors` (jsonb array) · `sizes` (jsonb array) · `tags` (jsonb array) · `rating` (numeric) · `reviews` (int) · `views` (int) · `new_in` (bool) · `updated_at` · `image_source_url` (nullable — original hotlinked retailer URL for `image`, kept for re-processing) · `images_source_urls` (jsonb array, nullable — original URLs for `images`, same order)

### `offers`
`id` (PK, uuid, default `gen_random_uuid()`) · `product_slug` (FK → `products.slug`, cascade delete) · `store` (FK → `stores.slug`) · `price` (base unit) · `original_price` (base unit) · `currency` (text, always `"USD"` today — it labels the base-unit currency, not a display currency) · `availability` (text: `"IN STOCK" | "LOW STOCK" | "OUT OF STOCK"`) · `product_url` · `coupon_code` (nullable) · `shipping` · `updated_hours_ago` (int) · `sponsored` (bool) · `updated_at`

A product can have many offers (one per store). `bestOffer()` (implemented independently in both repos — keep the tie-break logic identical) picks the lowest `price`.

### `deals`
`id` (PK, text, e.g. `"DL-<timestamp36>"`) · `slug` (unique) · `title` · `product` (display name) · `brand` (FK → `brands.slug`) · `category` · `subcategory` (nullable) · `original_price` (base unit) · `price` (base unit) · `code` (nullable) · `deal_type` · `badges` (jsonb array) · `description` · `terms` (jsonb array) · `expires_in_hours` (int) · `status` (`"ACTIVE" | "UPCOMING" | "EXPIRED" | "SOLD OUT" | "PAUSED"` — **note**: the admin panel's `DealStatus` type only lists `ACTIVE | PAUSED | EXPIRED | UPCOMING`, missing `SOLD OUT` which the site's type includes; reconcile this if it ever causes a mismatched dropdown/rendering) · `image` · `tags` (jsonb array) · `merchant_url` · `network` · `campaign` · `sub_id` · `tracking_id` · `clicks` (int — **real now**, see below) · `featured` / `flash` / `sponsored` (bool)

`clicks` used to be a static number frozen in at seed/import time — nothing ever wrote to it. The site repo's `scripts/migration-2026-10-click-tracking.sql` adds a `increment_deal_clicks(p_deal_id text)` Postgres function (`security definer`, granted to `anon`/`authenticated`) that can only ever increment `clicks` by 1 for one deal id — nothing else about the row is writable through it, so this doesn't reopen the `is_admin()` write lockdown on `deals`. The site calls it (`src/lib/track-click.ts`'s `trackDealClick()`) on every real "Get Deal" click (`DealCard.tsx` and `deal.$slug.tsx`). `deals` is already in the `supabase_realtime` publication, so a click also live-updates anyone with the site open in another tab. The admin panel's Analytics tab now treats "Total clicks" as real measured data; "Affiliate clicks"/CTR/conversion rate/revenue/EPC are still fixed-percentage assumptions applied to that real number, labeled "estimated" in the UI — real numbers for those need actual affiliate-network API integration, not implemented.

### `sale_events`
`id` (PK, text, e.g. `"SE-<timestamp36>"`) · `store` (FK → `stores.slug`) · `title` · `discount` · `"window"` (text — **quoted in SQL, it's a reserved keyword**; values like `"today" | "tomorrow" | "this-week" | "next-week" | "this-month"`) · `detail` · `code` (nullable)

### `coupons`
`id` (PK, text) · `brand` (FK → `brands.slug`) · `title` · `description` · `code` · `discount` · `expires_in_hours` (int) · `used_today` (int) · `success_rate` (numeric)

### `reviews`
`id` (PK, uuid) · `product_slug` (FK → `products.slug`, cascade delete) · `author` (default `'Anonymous'`) · `rating` (int, 1–5) · `comment` · `created_at`. Shopper-submitted from the product page — the one table the public site itself writes to directly, insert-only, no admin gate.

### `admin_users` / `is_admin()`
`admin_users`: `user_id` (PK, uuid, FK → `auth.users.id`) · `created_at`. `is_admin()` is a `security definer` SQL function (`select exists (select 1 from admin_users where user_id = auth.uid())`) defined in the site repo's `supabase/schema.sql`, live in the project. This is the gate the newer write policies below check — a request must be both `authenticated` (a real Supabase Auth session) **and** have a row in `admin_users`, not just any logged-in user. To grant someone admin: sign them up/in once (e.g. via the admin panel's `/login`), then `insert into admin_users (user_id) values ('<their-auth-uid>');` using the service-role key or the SQL Editor. No public read/write policy exists on `admin_users` itself.

### `nav_items` (added for the admin panel's Navigation section)
`slug` (PK, text) · `label` · `href` · `sort_order` (int) · `visible` (bool) · `updated_at`. Drives the public site's header nav (`Header.tsx`'s `useLiveNav()`) — a hardcoded fallback array in that file is used until this loads (and if it's ever empty). `href` is free text (admin-editable) so the site renders nav links as plain `<a>` tags, not typed `Link to`/`search` — don't assume it's a route the typed router knows about.

### `pages` (added for the admin panel's Pages/CMS section)
`slug` (PK, text) · `title` · `content` (plain text — paragraphs separated by a blank line, same convention as the site's static `guides`; deliberately not HTML, no `dangerouslySetInnerHTML` anywhere) · `meta_description` (nullable) · `status` (`'DRAFT' | 'PUBLISHED'`) · `updated_at`. Rendered at the site's `/pages/$slug`; only `PUBLISHED` rows are visible there (public read policy is `using (status = 'PUBLISHED')`, not a blanket `using (true)`).

### `faqs` (added for the admin panel's FAQ section)
`id` (PK, text, e.g. `"FAQ-<timestamp36>"`) · `page` (text, added via `scripts/add-faq-page-column.sql`; not a DB CHECK constraint, just a closed set the admin UI offers tabs for — `'general' | 'homepage' | 'deals' | 'stores' | 'brands'`, defaults to `'general'` so pre-existing rows keep showing on `/faq`) · `section` (text — free-form grouping within a page, e.g. `"Orders"`, `"Shipping"`) · `question` · `answer` · `sort_order` (int) · `updated_at`. Currently rendered only at the site's `/faq` (all rows, regardless of `page`, grouped by `section`, with `FAQPage` JSON-LD generated from the live rows) — **the site does not yet filter or split by `page`**; that's the admin panel organizing ahead of a site-side change. To actually show `page`-scoped FAQs on the homepage/deals/stores/brands pages, the site needs its own per-page query (`.eq('page', 'homepage')` etc.) and a rendered FAQ block on each of those routes — not done yet.

### `banners` (added for the admin panel's Banners section; see `scripts/create-banners-table.sql`)
`id` (PK, text, e.g. `"BANNER-<timestamp36>"`) · `placement` (`'hero' | 'promo'`, not a DB CHECK-backed closed set beyond the `check` in the create-table statement) · `image_url` · `alt` (default `''`) · `title` (nullable — only rendered for `promo`) · `subtitle` (nullable — only rendered for `promo`) · `href` (nullable; free text, rendered as a plain `<a href>` on the site, not a typed `Link`, same convention as `nav_items`) · `sort_order` (int) · `visible` (bool) · `updated_at`. `placement = 'hero'` rows are the full-bleed rotating background images behind the homepage's search box (`HeroCarousel.tsx`); `placement = 'promo'` rows are the 3-across banner row further down the homepage (`index.tsx`'s promo section) — the site only renders the first 3 `promo` rows by `sort_order`, but nothing enforces "exactly 3" at the DB level. The site's `/` loader fetches `visible = true` rows ordered by `sort_order` and falls back to hardcoded defaults (today's original hero/promo content) when the table is empty or unreachable, so the homepage never goes blank. `heroSrcSet()` (`HeroCarousel.tsx`) only builds a responsive `srcset` for `images.unsplash.com` URLs — an admin-uploaded image from any other host renders as a plain, non-resized `<img src>`.

### `blog_posts` (added for the admin panel's Blog section; see `scripts/create-blog-table.sql`)
`slug` (PK, text) · `title` · `excerpt` · `category` (free text, not a DB CHECK constraint — `BLOG_CATEGORIES` in the admin panel's `types/catalog.ts` is just a datalist suggestion set) · `read_time` (free text, e.g. `"5 min"`) · `author` (default `'DealsCanvas Editorial'`) · `image_url` · `image_url_2` (optional, nullable text — second, mid-article image; run `scripts/add-blog-image-url-2.sql`) · `body` (plain text, paragraphs separated by a blank line — same convention as `pages.content`) · `status` (`'DRAFT' | 'PUBLISHED'`) · `published_at` · `updated_at`. Public read policy is `using (status = 'PUBLISHED')`, same as `pages`. Site reads via `src/data/blog.ts`'s `fetchPublishedBlogPosts()` (ordered by `published_at` descending), which both `/blog` and `/blog/$slug`'s loaders call, and falls back to that file's original hardcoded `defaultBlogPosts` array when the table is empty or unreachable — the site never has an empty blog because nobody's written a post through the admin panel yet. The site's `body` array (one string per paragraph, used for the "split at the midpoint for an in-article ad" layout) is derived by splitting the DB's single `body` text field on blank lines, not stored as an array.

### `site_filters` (added for the admin panel's Filters section; see `scripts/create-site-filters-table.sql`)
`id` (PK, text, e.g. `"FILT-shop-category"`) · `section` (`'shop' | 'deals'`) · `key` (text — identifies which hardcoded filter a row overrides; the site only recognizes a fixed set per section, see the admin panel's `types/catalog.ts`'s `FILTER_KEYS_BY_SECTION`: shop = `category|gender|price|brand|sort`, deals = `category|brand|dealType|discount|price|includeExpired|sort` — this is not a free-form "any filter" system) · `label` · `control_type` (`'select' | 'range' | 'checkbox' | 'sort'`) · `display_style` (`'dropdown' | 'chips' | 'checkbox-list'`, nullable — only meaningful for `select`/`sort`) · `enabled` (bool) · `sort_order` (int) · `options` (jsonb, nullable array of `{value,label}` — `null` means "use the site's own data-derived list" for `category`/`brand`/`dealType`, whose choices come from live catalog data; for `gender`/`sort` the site has its own hardcoded default when no row/override exists) · `min_value`/`max_value`/`step_value` (numeric, nullable — only for `control_type = 'range'`) · `updated_at`. Public read is `using (true)` (same as `nav_items`/`banners`), admin write via `is_admin()`. Site reads via a client-side hook on `/shop` and `/deals` (same "hardcoded fallback + live override" convention as `nav_items`) — a row here patches that one filter's enabled/label/style/order/options/range bounds; a key with no row at all still shows using the site's built-in default, so the admin panel can start empty without breaking either page.

### `site_theme` (added for the admin panel's Themes section; see `scripts/create-site-theme-table.sql`)
Single-row config table — `id` (PK, text, always `'singleton'`) · `active_theme` (`'default' | 'christmas'`, CHECK-constrained — a closed set of code-built themes, not an admin-authored custom-color system) · `updated_at`. This table only stores *which* theme is selected; the theme's actual palette, decorative effect and homepage copy are all code-defined in the site repo per key — see `src/styles.css`'s `[data-theme="..."]` blocks (currently overrides `--clay`/`--sage`/`--ring`, the same tokens already used sitewide for discount/urgency and trust/info, so a theme reskins real UI rather than adding new one-off colors), `src/components/SnowfallEffect.tsx` (lazy-loaded, only mounted while `christmas` is active), and `src/routes/index.tsx`'s festive homepage copy. Public read is `using (true)`, admin write via `is_admin()`. Site reads via `src/lib/site-theme.ts`'s `useActiveTheme()` (same "hardcoded default + live override" convention as `nav_items`/`site_filters`) — starts at `'default'` until the client fetch resolves, falls back to `'default'` if the table is empty/unreachable/holds an unrecognized value. Adding a new theme means adding its key to both repos' closed sets (admin panel's `types/catalog.ts`'s `SITE_THEMES`, site's `src/lib/site-theme.ts`'s `ThemeKey`) and building its actual palette/effect/copy in the site repo — this table alone does nothing for an unbuilt key.

### `contact_messages` (defined in the site repo's schema.sql; table itself was missing from the live project until the admin panel's `create-cms-tables.sql` created it)
`id` (PK, uuid) · `name` · `email` · `subject` (default `''`) · `message` · `created_at` · `status` (`'NEW' | 'READ' | 'RESOLVED'`, added by the admin panel's script — not in the site repo's original definition) · `updated_at` (same). Written only by the site's `/contact` form (anon insert-only, no public read at all — not even `authenticated` without `is_admin()`); the admin panel's Contact Queries section reads/triages/deletes via `is_admin()`-gated policies.

### `network` values (CHECK-constrained on `brands`/`stores`/`deals`)
Closed set — Postgres will reject anything else:
`"Rakuten Advertising" | "Impact" | "Awin" | "CJ Affiliate" | "Admitad" | "Amazon Associates"`

## Row Level Security — current live state

**This section changed materially and should be re-verified empirically
before being trusted, not just read** — both repos' SQL scripts have
independently touched policies over time (see History), and the site repo's
`supabase/schema.sql` was rewritten at some point to introduce a real
`is_admin()` gate (see the `admin_users` table above) without a
corresponding update landing here until now. Last verified empirically
(signed in as a real `admin_users`-registered user and attempting real
writes against the live project):

- **Read**: `anon` key can read `brands`, `stores`, `products`, `offers`,
  `deals`, `sale_events`, `coupons`, `reviews`, `nav_items`, `faqs`,
  `banners`, `site_filters`, `site_theme` — plus `pages` and `blog_posts`
  where `status = 'PUBLISHED'`. `admin_users` and `contact_messages` have no
  public read policy at all.
- **Write**: confirmed live that a logged-in, `admin_users`-registered
  session can currently insert/update/delete `products`, `brands`, `stores`,
  and `offers`. The exact policy each of those is currently satisfying
  wasn't fully disentangled (the admin panel repo's older, broader
  `to authenticated with check (true)` policies from `rls-policies.sql` /
  `restore-products-rls.sql` and the site repo's newer `is_admin()`-gated
  ones can coexist — Postgres RLS is permissive/OR'd, so either one passing
  is enough) — **don't assume today's live behavior for `products`/`brands`/
  `stores` matches what either individual script alone would produce; verify
  empirically if it matters.**
- `offers`, `deals`, `sale_events`: the site repo's `schema.sql` now defines
  these as `to authenticated using (is_admin()) with check (is_admin())`,
  replacing an earlier wide-open `"public write" using (true)` policy — a
  real fix for a previously-flagged vulnerability (anyone holding the public
  anon key, which ships in both apps' bundles, could previously write with
  no login at all). If you find anon can still write to these three, the old
  policy wasn't actually dropped when the new one was added — check for it.
- `nav_items`, `pages`, `faqs`, `banners`, `blog_posts`, `contact_messages`,
  `site_filters`, `site_theme`: new tables, so they started with the
  `is_admin()` model from day one rather than inheriting the older gap —
  see their per-table entries above.
- `products`/`brands`/`stores`/`coupons` do **not** have an `is_admin()`
  write policy defined in the site repo's `schema.sql` at all (only
  `offers`/`deals`/`sale_events` do) — their write access currently comes
  entirely from the admin panel's own `to authenticated with check (true)`
  scripts, which check real Supabase Auth but not `admin_users` membership.
  **Not yet consolidated onto the same `is_admin()` model as offers/deals/
  sale_events** — worth doing at some point so "who counts as an admin" is
  answered in exactly one place, not two different policies with two
  different notions of "authenticated".

## Realtime

`supabase_realtime` publication currently includes **all of**: `products`,
`offers`, `deals`, `sale_events` (verified live). `brands`, `stores`,
`coupons`, `reviews`, `nav_items`, `pages`, `faqs`, `banners`, `blog_posts`,
`contact_messages`, `site_filters`, `site_theme` are not in the publication —
no current UI needs live updates for those (the site's nav fetch, CMS pages,
FAQ page, homepage banners, filter config, theme selection, and blog all
just re-query on page load; there's no
open-tab-needs-to-update-without-reload requirement for any of them the way
there is for prices/availability).

- Site's consumer: `src/lib/live-catalog.ts` — subscribes to all four
  published tables, mutates the shared in-memory `products`/`deals`/
  `saleEvents` arrays/objects in place, exposes `useCatalogVersion()` for
  components to opt into re-rendering on change. On mount it also does a
  one-time full re-fetch (`hydrateFromSupabase()`) to catch anything written
  while no browser tab was subscribed — Realtime never backfills past events.
- **Any component/route in the site that reads a live price/availability/
  deal/sale-event field directly (not through `ProductCard`/`PriceCompare`/
  `DealCard`, which already call the hook) must call `useCatalogVersion()`
  itself**, or it will silently show stale data after an admin edit. This
  exact gap caused a real bug: the homepage's "Same Product. Different
  Price." section and the deal detail page (`deal.$slug.tsx`) read prices
  directly and had no hook call.
- Admin panel does not currently subscribe to realtime itself — it reloads
  the affected table after every write (`reload()` in `src/lib/data.ts`), so
  it doesn't need `useCatalogVersion`-equivalent wiring, but if it ever adds
  a second open tab/session scenario, this is where that would go.

## Image & logo storage

Product photos and brand/store logos used to be hotlinked directly from
retailer CDNs (`n.nordstrommedia.com`, `cdn-images.farfetch-contents.com`,
`cdn.shopify.com`, `m.media-amazon.com`, `images.puma.com`,
`mediahub.prettylittlething.com`) and logo/favicon services
(`cdn.worldvectorlogo.com`, `icons.duckduckgo.com`, `api.iconify.design`) —
huge (some 2640×2641, 600+ KB) and outside our control (a retailer changing
a URL or blocking hotlinking breaks the image with no warning). The admin
panel repo's `scripts/` now process these once and re-host them from our
own Supabase Storage.

- **Buckets** (both public): `product-images` (products) and `brand-logos`
  (brands under a `brands/` path prefix, stores under `stores/`). Created
  idempotently by the scripts themselves (`ensurePublicBucket()` in
  `scripts/lib/image-pipeline.mjs`) — no manual dashboard setup needed.
- **Blog images**: a third public bucket, `blog-images`, written to from the
  browser by the admin panel's Blog form ("Upload" button next to the cover
  image URL, `src/lib/uploadImage.ts`). Unlike the two above it is **not**
  created by a script: run `scripts/create-blog-images-bucket.sql` once in the
  Supabase SQL Editor (bucket + admin-only insert/update/delete policies via
  `is_admin()`; 5 MB limit, JPG/PNG/WebP/GIF/AVIF). `blog_posts.image_url`
  still just stores a URL, so pasted links and uploaded images both work.
- **Product images**: two WebP variants per source URL, 480w and 960w
  (quality ~75), at `products/<slug>/<sha1(sourceUrl)-first-10-hex>-{480,960}.webp`.
  **The 960w URL is the one written to `products.image`/each entry of
  `images`** — that's the only URL stored in the database. The 480w sibling
  is uploaded to the same path with `-960.webp` replaced by `-480.webp`
  (same slug, same hash — only the width suffix differs), so the site can
  derive it with a plain string replace instead of a second stored column:
  `stored.replace(/-960\.webp$/, "-480.webp")` gets you the 480w URL for a
  `srcSet`/`<picture>` without any schema or query change. Both variants
  always exist together (uploaded in the same call) or neither does, so
  this derivation is safe to rely on for any URL that actually came from
  this pipeline — guard it (fall back to the stored URL alone) for any
  `image`/`images` value that predates this and is still a raw retailer
  URL, since those obviously have no `-480`/`-960` sibling.
- **Logos**: SVGs are copied through untouched; raster favicons/icons are
  converted to a single WebP capped at 256×256. Path:
  `brand-logos/{brands,stores}/<slug>-<hash>.{svg,webp}`.
- **Idempotency**: the path is fully determined by `slug` + a hash of the
  *source* URL, so re-running any of these scripts against the same source
  is a no-op past the first successful run (existence is checked before
  uploading) — safe to re-run seed.js or either backfill script freely.
- **Original URLs are preserved**, not discarded: `image_source_url` /
  `images_source_urls` / `logo_source_url` (see the table entries above) —
  so a source can be re-processed later (e.g. quality settings change)
  without needing it re-supplied from outside the database.
- **Scripts** (admin panel repo, run locally with the service-role key —
  see `.env.example`, non-`VITE_`-prefixed `SUPABASE_URL` /
  `SUPABASE_SERVICE_ROLE_KEY`, added specifically for these):
  - `scripts/seed.js` — CSV product import; processes each product's
    image + gallery as part of importing it.
  - `scripts/backfill-product-images.mjs` — one-off, processes products
    already in the DB (`--force` to reprocess everything, otherwise skips
    rows that already have `image_source_url`).
  - `scripts/backfill-brand-logos.mjs` — needs a `logo-map.json`
    (`{brands: {slug: url}, stores: {slug: url}}`) produced by running
    `npx tsx scripts/export-logo-map.ts` **in the site repo** (logo URLs are
    computed by `brandLogo()`/`storeLogo()` there, not stored anywhere in
    the DB) and copied over.
  - All three: 4-way concurrency limit (`runWithConcurrency` in
    `image-pipeline.mjs`), a failed image never aborts the run — the
    product/brand/store just keeps its original URL, gets logged, and is
    counted in a processed/skipped/failed summary printed at the end.
- **Site repo still needs updating to actually use this** (not done as
  part of adding these scripts — a separate follow-up):
  - Products need **no change** — images render via a plain
    `<img src={imageSrc}>` (`src/components/Tile.tsx`), so once `image`/
    `images` point at Storage URLs the site picks them up automatically.
  - `src/data/catalog.ts`'s `brandLogo()` and `src/data/stores.ts`'s
    `storeLogo()` (consumed by `src/components/BrandMark.tsx`) still return
    the old hardcoded/favicon URLs — they'd need to prefer a DB-fetched
    `brand.logo_url`/`store.logo_url` once populated, falling back to the
    existing logic for any brand/store where it's still null.

## Verification convention

Both repos favor small, throwaway diagnostic scripts (using the service-role
key from the site repo, or plain anon-key scripts) run with `node`/`npx tsx`
to empirically confirm RLS/realtime behavior against the *live* database
rather than trusting a checked-in `.sql` file was actually the last thing
run — policies here have drifted from file history at least once already
(see History). Delete these scripts immediately after use; never commit them.

## History (context for judgment calls, not exhaustive)

- Site originally shipped `offers`/`deals`/`sale_events` with `anon`-writable
  RLS ("no real admin auth yet"). The admin panel repo later added real
  Supabase Auth + its own `to authenticated` policies, intending to tighten
  this — but the original wide-open policy was never dropped, so it's still
  wide open in practice (see RLS section above).
- `products` was originally **not** in the realtime publication; the admin
  panel's `scripts/enable-products-realtime.sql` added it after
  discovering products created in the admin panel never appeared live on the
  site.
- The site's `products` table was migrated from an `id`-keyed to a
  `slug`-keyed primary key partway through this project (see "Product
  identity" above) — this silently dropped the admin panel's insert/update/
  delete policies on `products` (policies don't survive a table recreation),
  which `restore-products-rls.sql` was written to fix. If `products` is ever
  recreated again (not just altered), remember write policies need re-adding.
- The site repo's `supabase/schema.sql` was rewritten at some point to add
  `admin_users`/`is_admin()` and gate `offers`/`deals`/`sale_events` writes
  on it, dropping the old wide-open anon policy on those three — a real fix
  for the vulnerability this file used to flag as an accepted gap. That
  rewrite happened without a corresponding update to this file, so this file
  described a security model that no longer matched reality for a while —
  exactly the kind of drift this file exists to prevent. `products`/
  `brands`/`stores`/`coupons` were never migrated onto the same model; see
  the RLS section above.
- The site's `/contact` form (`src/routes/contact.tsx`) was written against
  a `contact_messages` table defined in `schema.sql`, but that table was
  never actually created in the live project — every real contact form
  submission was silently failing (into a toast error) until the admin
  panel's `scripts/create-cms-tables.sql` created it (idempotently
  mirroring the site's definition) while adding the Navigation/Pages/FAQ/
  Contact-Queries admin sections. Worth remembering: a table being fully
  defined in a repo's schema file doesn't mean it exists live — verify.
- The admin panel repo's `scripts/seed.js` (and the `static-data.js` it
  imports) was **effectively broken and unrunnable** before being fixed
  alongside adding image processing: `seed.js` used CommonJS `require()`
  under a `"type": "module"` `package.json` (a hard `ReferenceError`, not
  just stale), and `static-data.js`'s `deals`/`sale_events` arrays had drift
  from the live schema (`product_id: null` — no such column on `deals`;
  `time_window` — the real column is `"window"`) that would have made even
  a fixed-ESM version fail to insert. All three fixed together. The actual
  live CSV product import path is, and remains, the admin UI's own **Import
  Feed** modal (`ImportFeedModal.tsx` → `bulkImportProducts()` in
  `src/lib/data.ts`), which runs client-side in the browser — `seed.js` is
  a separate, Node-only path (needed because image processing via `sharp`
  can't run in a browser) and does not get the same image processing the
  Import Feed modal doesn't have either; see "Image & logo storage" above.
- The admin panel's Pages section (CMS-managed `pages` table) was found
  empty when a request came in to "show privacy policy, about us, etc." —
  investigated and confirmed there's no bug: those pages are hand-coded,
  fully custom-designed routes in the site repo (`about.tsx`, `privacy.tsx`,
  `terms.tsx`), never rows in `pages`, so the CMS section correctly shows
  nothing for them. Deliberately did **not** seed decoy rows under similar
  slugs — a `pages` row lives at `/pages/<slug>`, a different URL from the
  real hardcoded routes, so it would just be disconnected duplicate content
  an editor could confuse for the live page. If these should become
  admin-editable, the real fix is rewiring `about.tsx`/`privacy.tsx`/
  `terms.tsx` to read from `pages` (or an equivalent dedicated table),
  giving up their bespoke layouts for plain-text CMS content — not done,
  flagged for a decision before touching it.
- Removed the Sales admin section (sidebar tab, `admin/sales.tsx`,
  `SaleEventForm.tsx`) per explicit request. `sale_events` itself, its
  `data.ts` CRUD helpers, and the Dashboard's sale-event count stat are
  untouched — there is just no admin UI to create/edit/delete a sale event
  anymore. The site's sales calendar still reads `sale_events` directly and
  is unaffected.
- Added `faqs.page` (`scripts/add-faq-page-column.sql`) so FAQs can be
  scoped per site page instead of all living on one `/faq` list — see the
  `faqs` table entry above for the current admin-only state and what the
  site still needs to actually use it.
