# Multi-tag fuzzy search

[简体中文](multi_tag_search.md) | **English**

Multi-tag fuzzy search finds comics that match several tags at once, such as "全彩" (full color) + "连裤袜" (pantyhose). It first expands the keywords locally, then searches the selected comic sources online, and finally merges and deduplicates the results and verifies every tag locally.

The examples keep Chinese tags, because most Chinese comic sources use them.

## Where to find it

- Graphical interface (Android, iOS, macOS, Windows, Linux): open the search page, tick "Multi-tag Fuzzy Search" below "Aggregated Search" (the two are mutually exclusive), enter several tags in the search bar at the top, and press Enter. Comic sources, options, and search history share the same interface as ordinary search.
- To use multi-tag search by default whenever you open the search page, choose "Multi-tag Fuzzy Search" under "Settings → Explore → Default Search Target".
- When a single-source search with several words finds nothing, a card at the bottom of the results page lets you search the same keywords with multi-tag fuzzy search.
- On the tag and category pages that open when you tap a tag or category while reading, tap "Filter by tags" in the upper right to add tags to the current results. For example, open "全彩" and then filter by "连裤丝袜". See [Filtering on tag and category pages](#filtering-on-tag-and-category-pages).
- Headless CLI and HTTP API: use the `multi-search` command; see [Headless usage](#headless-usage).

## Platform support

| Platform | Support |
| --- | --- |
| Android / iOS | Supported. Uses the same search and results pages as ordinary search; verified at phone (320px) and tablet (768px) widths |
| macOS / Windows / Linux desktop | Supported. Verified at desktop width (1280px); press Enter in the search bar to search |
| Headless (Linux/macOS/Windows CLI, Docker, HTTP gateway, MCP) | Supports the `multi-search` command (including paging with `--search-id` and continuing with `--resume`). `search`, `tags search`, and `categories get` support `--filter` for additional tag filtering and scanning several pages in a row, with uniform JSON output. For MCP, see [Connecting AI to Headless](headless_ai.en.md) |

All platforms share the same expansion, query planning, concurrency control, and local verification logic (`lib/utils/multi_tag_search.dart`) and the same filter pagination and conflict checks (`lib/utils/filtered_pager.dart`), so results are consistent. Settings saved in the GUI (matching mode, queries per tag, custom synonyms) also serve as defaults for Headless with the same data directory.

## Input rules

- Separate tags with spaces, commas, enumeration commas (、), semicolons, or plus signs, for example `全彩 连裤袜`.
- Put quotes around a tag that contains spaces, for example `"full color"`. The quotes of Chinese input methods, `“full color”`, work too.
- You can enter a comic source's tag syntax directly, such as `female:pantyhose$` or `female:"big breasts$"`. It is sent to the comic source as it is. Local comparison uses the tag name itself (Simplified/Traditional forms, synonyms, and tag translations still apply), and with a namespace such as `female:`, tags of the same name in other namespaces such as `male:` do not match.
- Put `-` before a tag to exclude it, for example `全彩 连裤袜 -ntr`. Excluded tags are filtered locally only and are never sent as queries. The full-width minus sign `－` of Chinese input methods also excludes.
- If the same tag is both required and excluded (for example `全彩 -全彩` or `连裤袜 -pantyhose`), the contradiction is reported at once and no request is sent to the comic source.
- The first tag that is not excluded is the "primary" tag and is searched online. The others are "filter" tags and are verified locally.

## Local expansion

Each tag is expanded into the following candidates, in order. Tap "Synonyms" in the search options to see the expansion of your current input:

1. The original word;
2. Its Simplified/Traditional Chinese conversions;
3. Synonyms and near-synonyms (about 35 built-in groups, plus your own), including their Traditional forms;
4. The corresponding tag in the EhTag Chinese-English table, for example `female:pantyhose` for "连裤袜";
5. Fuzzy matches (can be turned off): tags that contain the keyword. For example, "连裤" brings in "连裤袜" and "厚连裤袜". Fuzzy matching uses only the female, male, mixed, other, and language namespaces, so that names of artists, groups, and so on are not matched by mistake.

### Viewing the expansion

In the multi-tag options of the search page, or in the options behind the settings button in the upper right of the results page, tap "Synonyms" to open a read-only dialog that shows the words each tag in the search box is actually expanded into (it updates as you type). Ordinary expansions and fuzzy matches have different background colors. "Manage custom synonyms" at the bottom of the dialog takes you to "Settings → Explore".

### Managing custom synonyms

Open "Settings → Explore → Multi-tag search synonyms" (or follow the link from the dialog above):

- Tap "Add" in the upper right to create a group. In the input box, separate the words of the group with commas (or enumeration commas, equals signs, or vertical bars), with at least two words, for example `全彩, 彩漫, 彩页`;
- Tap a group or its edit button to change it, or the delete button to delete it;
- Expand the bottom of the page to view the built-in synonyms (about 35 groups, such as 连裤袜 = 连裤丝袜 = pantyhose). They always apply, cannot be changed, and need not be added again.

Words in one group count as the same tag in a multi-tag search. Custom synonyms are a global setting that does not change with the tags of the current search. Once saved, they apply immediately to all later multi-tag searches and take precedence over the built-in synonyms. They are stored in the setting `multiTagSearchSynonyms` as text with one group per line, separated by commas, and the Headless `multi-search` command reads the same data. Headless can also add synonym groups for a single search with `--synonyms`.

## How the online search works

For each selected comic source:

1. Decide which tag the online search starts from (the "primary" tag); see [Which tag to start from](#which-tag-to-start-from).
2. If there are several tags, first join all of them into one keyword and send a single "combined query".
3. Then send the candidates of the primary tag in expansion order. Their number is set by "Queries per tag" (4 by default; 1, 2, 4, 6, or 8).
4. If the comic source provides tag syntax (`onTagSuggestionSelected`), its own format is preferred, such as `female:pantyhose$`.

All requests share a global concurrency limit of 3. Requests to one comic source are sent one after another and are subject to [request protection](#request-protection), which lowers the risk of rate limiting. If a query fails, its later pages are not read, and the error appears in the status label of that source.

### Which tag to start from

A common tag (such as "全彩") has thousands of pages of results, while a rare one (such as "处女", virgin) has only a few. Starting from the common tag means turning many pages before finding comics that also match the rare tag; starting from the rare tag takes only a few. The choices are:

| Option | What it does | Available for |
| --- | --- | --- |
| Auto (rarest tag, default) | Reads the first page of each form of each tag (original word, Simplified/Traditional, synonyms; limited by "Queries per tag"), adds up the total page counts given by the source, starts from the tag with the lowest total (that is not 0), and filters the rest locally. If the source gives no total page count, input order is used | Multi-tag search; filtering on tag and category pages |
| Input order | Starts from the first tag (for filtering, the first added tag) | Multi-tag search; filtering on tag and category pages |
| Current page | Keeps the current tag or category list and its sorting (such as most liked), and only filters by the added tags locally | Filtering on tag and category pages only |

With "Auto" on a tag or category page, the total page count of the current list is compared too. If the current list is the rarest, that list and its sorting are kept. Otherwise the rarest added tag is searched in the same comic source, the current tag or category and the remaining tags are verified locally, and "Searching from (tag)" appears above the list. After switching to search, results are in the default order of that source's search, no longer the original sorting. At most the first 8 tags are compared. The estimate sends one request for each form of each tag. (When starting from a tag, all its forms are searched in turn, so looking only at the first form would underestimate it. For example, Simplified "连裤丝袜" has only 1 page while Traditional "連褲絲襪" has hundreds.) The first page of the current list is cached and not requested again when it is read later.

## Local verification and merging

- All tags, including the primary tag, are verified locally. A source's keyword search may return a comic only because its description mentions a word; such results are removed.
- When a comic has tags, only its tags, title, and subtitle are compared, not its description. The description is compared only when there are no tags. A hit on any synonym counts as a match. For comparison, everything is converted to Simplified Chinese and lowercase, with whitespace removed.
- Tags in Latin letters, such as English, are compared as whole words: `cat` does not match `catgirl` or `concatenate` but does match the plural `cats`. Scripts that do not separate words, such as Chinese and Japanese, are still compared by containment. Fuzzy matching expands only to tags that contain the input, not to shorter tags contained in it. For example, "黑丝袜" (black stockings) is not expanded to "丝袜" (stockings), so `-黑丝袜` does not exclude every comic with stockings.
- Comics that match any excluded tag are removed. Excluded tags are also compared against the title and use synonyms. For example, `-AI作画` also excludes comics whose title says "AI生成" (built-in synonym group: AI作画 = AI生成 = AI绘图 = AI绘画 = AI插画 = AI generated = AI art).
- Matching tags come first on cards, and duplicate tags of the same name (for example, when a tag and a category are both called "全彩") are shown only once.
- When list results have no tag information, results from the combined query are kept. For results only from primary tag queries, the other tags cannot be confirmed, so they are skipped, and the page shows how many were skipped.
- Within one comic source, results are deduplicated by comic ID. Results hit by several queries or coming from the combined query are ranked first.

## Results page

The results page follows the style of the original search: a search bar at the top (where you can edit the keywords and search again) and a settings button in the upper right for the comic sources and multi-tag options.

- **Searching one comic source**: the same as the single-source results page, a paginated (or continuously scrolling, depending on the "Display mode of comic list" setting) list of comic cards.
- **Searching several comic sources**: the same as aggregated search, one row per source with a horizontal preview of the first page of that source's filtered results. The scan progress appears below the row title. Tap a row to open that source's full results; for paging rules, see [Pagination](#pagination). The preview and the full results page share the results already fetched, so nothing is requested twice when you open it. A preview scans only a few pages before stopping; see [Preview scan pages with several sources](#preview-scan-pages-with-several-sources).
- Matching tags on cards are shown in an accent color and come first.
- If a source fails, its row shows the reason and a "Retry" button, and other sources are not affected.
- When there are no results, "No comics match all tags" is shown, together with the number of pages scanned and whether any results were skipped because the source's list has no tags.
- Keywords of a multi-tag search are written to the search history shared with ordinary search. Blank keywords are not.

### Preview scan pages with several sources

When you search several comic sources at once, they all start scanning together. If a rare combination of tags were scanned all the way to the "Pages per scan" limit, it could easily trigger rate limits. A preview therefore scans only 3 pages per source by default. You can change this to 5 or 10 under "Settings → Explore → Multi-tag search and tag filter" or in the settings dialog of the results page.

The table shows the maximum number of requests per source for two tags with "Queries per tag" at 4 (not counting retries after failures):

| Preview pages | Auto start | Input order | Notes |
| --- | --- | --- | --- |
| 3 (default, recommended) | 19 | 15 | Least likely to be rate-limited |
| 5 | 29 | 25 | Finds a few more for rare combinations, with slightly more requests |
| 10 | 54 | 50 | More complete previews for rare combinations, more likely to be rate-limited |

- Each scanned page includes 1 combined query and the forms of the starting tag (at most "Queries per tag"). Tags with fewer forms need fewer requests than the table shows.
- With the automatic start, the first page of each form of each tag is read to compare the number of results, and the starting tag's pages are reused directly. With more than two tags, each additional tag adds at most "Queries per tag" requests.
- Reaching the page limit of a preview does not count as a pause. If there are no results yet, the preview says so and lets you tap to keep looking. After you open the source, scanning continues from where it stopped, by "Pages per scan", and pages already read are not requested again.
- If you increase the number of pages, the preview scans only the difference.
- With a single comic source there is no preview, so this setting has no effect. Headless `multi-search` has no preview either; the number of pages it reads is still set by `--pages`.

## Pagination

Multi-tag search results and filtering on tag and category pages all have to remove non-matching comics locally, so the number left from each source page varies. They therefore use fixed-size pages that are fetched as you read:

- Each page has 20 comics. To read page N, source pages are fetched in order until the filtered results fill page N, the source ends, or the page limit per scan is reached.
- While loading, comics already found for this page are shown without waiting for all 20. "Stop" on the right of the progress row stops at any time.
- The total is unknown until the source ends, so the page number reads "Page N / ?". After that, the exact total is shown, such as "Page 2 / 2", and the next-page button is disabled.
- Jumping: while the total is unknown you can jump to any page, and pages are fetched in order up to that page (progress is shown above the list). If the source ends earlier, it stops at the last page. Once the total is known, page numbers out of range are rejected.
- The previous page and pages you have already seen use the results already fetched and are not requested again.
- Each read scans at most "Pages per scan" source pages (20 by default; 20, 50, or 100). If that does not fill a page, scanning pauses, the progress is shown in yellow with the number of pages scanned, and "Continue scanning" continues from where it paused, keeping what was found. A pause does not mean the end: the page number still shows "?", and nothing is fetched automatically while paused. If you turn to a later page it is blank, and after you tap "Continue scanning" the list returns to the original page and continues.
- If fetching fails, it is first retried automatically under [request protection](#request-protection). If it still fails and this page already has results, they are shown and scanning pauses with a message that the source is not responding. If this page has no results yet, the error and "Retry" are shown. Either way, a retry continues from the page that failed.
- A comic appears only once.

### Partial matches

When scanning pauses or reaches the end and this page is not full, a yellow notice below the list introduces "partial matches": comics with no excluded tag that match at least one required tag but not all of them. They are sorted by the number of matches, most first, and marked in yellow in the lower right of the card, for example "Partial match 1/2" (1 of 2 tags matched). At most 200 are kept. You can turn this off in the filter dialog or under "Settings → Explore → Multi-tag search and tag filter".

When filtering on a tag, category, or search results page, the total includes the current tag or category and the added tags; excluded tags are not counted. For example, when you filter the "全彩" category by "连裤丝袜 处女", a comic that has 全彩 and 连裤丝袜 but not 处女 is marked "Partial match 2/3". When starting from "Current page", comics come from the current category, so 全彩 counts as matched. When starting from "Auto" or "Input order", the search runs on the added tags, and 全彩 is verified locally and counted by actual matches. Both give the same number for the same comic. A comic is listed only if it matches at least one added tag; comics that match only the current tag or category are not listed. So when the current list is kept and only one tag is added, there are no partial matches.

### Request protection

Scanning many pages at once can send too many requests too quickly, so that the source stops responding, returns errors (such as HTTP 429), or temporarily restricts access. Requests from all bulk scans (multi-tag search, filtering on tag and category pages, and Headless `multi-search`) go through the same protection:

- Requests to one comic source are sent one at a time, at least "Request interval" apart (0.3 seconds by default; none, 0.3, 0.8, or 1.5 seconds). Different sources do not affect each other;
- A single request times out after 30 seconds;
- Connection errors and 5xx are retried automatically twice, after 1 and 2 seconds (exponential backoff). Timeouts are not retried (the original request may still be in progress) and pause the scan directly. Errors that need user action (Cloudflare verification, expired login) and missing resources (404) are not retried;
- When a source returns HTTP 429 (too many requests), that source pauses for 5 seconds and then continues. The wait doubles with consecutive rate limits (up to 2 minutes), and `Retry-After` is followed if the source sends it. Other sources are not affected;
- If retries still fail, scanning pauses and suggests continuing later;
- When a source returns a rate limit or requires login or human verification, no more expansion queries or estimate requests are sent to it this time;
- When 2 queries in a row to the same source fail because of timeouts, no network, or server errors (still failing after retries), the remaining forms and estimate requests are not tried this time. Any success in between resets the count;
- Tapping "Stop" during scanning or estimating pauses (it is not shown as an error), and the interrupted page is read again when you continue;
- Source pages already fetched are cached. Changing or removing filter tags or switching the starting point filters them again directly without repeated requests, and the first pages read for the estimate are reused too;
- The number of pages per scan is limited, you can stop a scan at any time, and leaving the page cancels it automatically.

## Filtering on tag and category pages

Tapping a tag (such as "全彩") while reading opens the search results of that tag, and tapping a category opens the category page. Both have a "Filter by tags" button (a funnel icon) in the upper right for adding tags to the current results:

1. Tap the funnel icon and enter the tags to add, separated by spaces, with a leading `-` to exclude, for example `连裤丝袜 -ntr`. Press Enter or "+" to add them.
2. The dialog shows the expansion of each tag (Simplified/Traditional, synonyms, EhTag translations, and fuzzy matches, the same as in multi-tag search) and the options "Start from", "Show partial matches", "Pages per scan", and "Request interval". This area has a fixed height, so the "Confirm" button does not move when you add tags. Tap "Confirm" to start filtering.
3. A filter bar appears above the list, showing the added tags as chips (excluded tags are red with a prohibition icon). Tap × on a chip to remove that tag, or "+ Add" to add more. The funnel icon becomes solid while filtering. Removing all tags restores the original results.
4. The scan progress is shown below the filter bar: the number of source pages scanned, the number of matches, the number skipped for lack of tags, and a "Stop" or "Continue scanning" button. When there are no results, one message is shown in the middle and the progress is not repeated.

With "Current page", filtering keeps all the original conditions of the page, such as the search options of a tag page or the sorting of a category page. With "Auto", they are kept only when the current list is the rarest; see [Which tag to start from](#which-tag-to-start-from). Changing these options filters again under the new conditions and keeps the added tags. Filter results are paged as described in [Pagination](#pagination).

### Conflicts between tags and categories

An added tag is compared with the current tag or category and with the tags already added (also considering Simplified/Traditional forms, synonyms, and EhTag translations, but not fuzzy matches). A conflicting tag is not added, and the dialog explains why:

| Situation | Example | Handling |
| --- | --- | --- |
| Same as the current tag or category | Adding "全彩" or `full color` in the "全彩" category | Not added: all results match it anyway |
| Excludes the current tag or category | Adding `-连裤袜` on the `female:pantyhose` tag page | Not added: the result would always be empty |
| Duplicates an added tag | "全彩" is there, and you add `full color` | Not added |
| Contradicts an added tag | "全彩" is there, and you add `-全彩` | Not added: it would be both required and excluded |

A category name is not necessarily a tag on comics (for example "排行榜" (rankings) or "最新" (latest)). Such categories never conflict with any tag, and added tags are compared locally as usual. When "Auto" or "Input order" switches to searching for the added tags, such a category is no longer verified locally as if it were a tag (previously this turned almost every result into a partial match). If it cannot be determined whether the category is a tag, the current category list is kept and filtered locally. Filtering on a search results page keeps the options of the original search (sorting, language, and so on).

### Comic sources whose lists have no tags

Local filtering depends on the tags that a comic source provides in its lists. Some sources' lists have no tag information:

- If none of the comics on the first source page has tags, scanning stops immediately and "This source's list has no tag info, so it cannot be filtered" is shown;
- If nothing matches, the page offers a "Use Multi-tag Fuzzy Search" button, which combines the current tag (or category name) with the added tags and searches the same comic source again with multi-tag fuzzy search.

## Settings

| Setting | Description | Default |
| --- | --- | --- |
| Matching | "Synonyms only" or "Fuzzy matching" (also expands to tags that contain the keyword) | Fuzzy matching |
| Queries per tag | Maximum number of queries sent for the primary tag | 4 |
| Search in | Comic sources to search; several can be chosen from the source list in the search settings | All |
| Where multi-tag search starts | Auto (rarest tag) or input order | Auto |
| Where tag filtering starts | Current page, auto, or input order | Auto |
| Show partial matches | After scanning stops, list comics that match only some of the tags | On |
| Pages per scan | Maximum number of source pages per scan before pausing | 20 |
| Request interval | Minimum interval between two requests to the same comic source during bulk scans | 0.3 seconds |
| Preview scan pages with several sources | Maximum pages scanned per source for the preview when searching several sources (3, 5, 10) | 3 |

Change the first three in the multi-tag options of the search page or the settings of the results page, and the others in the filter dialog or under "Settings → Explore → Multi-tag search and tag filter". They are stored in `multiTagSearchFuzzy`, `multiTagSearchMaxQueries`, `multiTagStartStrategy` (`auto`/`input`), `tagFilterStartStrategy` (`current`/`auto`/`input`), `tagFilterShowPartial`, `tagFilterScanPages`, `sourceRequestInterval` (milliseconds), and `multiTagPreviewPages`, and custom synonyms in `multiTagSearchSynonyms`. The graphical interface reads more results through pagination. Headless can still read several pages at once with `--pages` (by default it reads `multiTagSearchPages`, which is 1).

## Headless usage

```bash
./venera_netmatic --headless --json multi-search 全彩 连裤袜
./venera_netmatic --headless --json multi-search 全彩 连裤袜 -ntr --sources '["picacg","ehentai"]'
./venera_netmatic --headless --json multi-search 连裤 --max-queries 6 --pages 2 --limit 20
./venera_netmatic --headless --json multi-search 女仆 全彩 --synonyms '["女仆, 女佣, maid"]' --no-fuzzy
./venera_netmatic --headless --json multi-search 全彩 连裤丝袜 处女 --start auto --partial --request-interval 800
```

Pass tags as separate arguments. A single argument that contains spaces is treated as one whole tag, such as `'full color'`. An argument without spaces can still separate several tags with commas, plus signs, and so on.

| Option | Description | Default |
| --- | --- | --- |
| `--sources '["key"]'` | Comic sources to search, a JSON array of strings | The sources in the app's search settings; all searchable sources if not set |
| `--max-queries N` | Maximum number of queries sent for the primary tag, 1–8 | App setting, 4 by default |
| `--pages N` | Pages read per query, 1–3 | App setting, 1 by default |
| `--no-fuzzy` | Turns off fuzzy matching | App setting, on by default |
| `--synonyms '["a, b, c"]'` | Additional synonym groups for this search, one group per string, in the same format as custom synonyms | None |
| `--start auto\|input` | Which tag the online search starts from. With `auto`, each source makes its own estimate and starts from the rarest tag | App setting, `auto` by default |
| `--partial` | Also returns partial matches (`partial`, sorted by number of matches, limited by `--limit`) | Not returned |
| `--request-interval MS` | Minimum interval between two requests to the same source (milliseconds, 0–10000). Failures are also retried automatically with backoff | App setting, 300 by default |
| `--offset N` / `--limit N` | Result pagination; limit is at most 1000 | 0 / 50 |
| `--with-description` | Returns `description` in `items` and `partial` | Not returned |
| `--scan-budget SECONDS` | Time budget of this search (1–3600). When it is used up, the search stops and returns what it has found, with `complete` set to `false` | 240 |
| `--search-id ID` | Pages through the results of an earlier search (with `--offset/--limit/--partial`) without contacting the comic sources again. Cannot be combined with tags | — |
| `--resume ID` | Continues an earlier search. If it was incomplete, it is finished; if it was complete, each query reads another `--pages` pages (up to 50 in total). Cannot be combined with tags | — |
| `--timeout SECONDS` | Execution limit of the whole command. A single source request also has a limit of 60 seconds | 360 |

Fields of the returned `data`:

| Field | Description |
| --- | --- |
| `searchId` | ID of this search, for `--search-id` and `--resume`. The resident worker keeps it for 30 minutes (up to 20 searches); after that it returns `search_expired` |
| `complete` | Whether the search finished the configured number of pages. When `false`, `stopReason` is `budget` and you can continue with `--resume` |
| `groups` | Expansion of each tag: `input`, `role` (`primary`, `filter`, or `exclude`), and `variants` (`text`, `kind`, and `tag` for EhTag translations) |
| `options` | The comic sources, number of queries, pages, fuzzy matching switch, and starting strategy `start` actually used |
| `sources` | State of each source: `state` (`done`/`error`), number of requests, raw results, and matches, `unverifiedSkipped`, and `errors`. In automatic mode also the actual starting tag, `startTag` |
| `total`, `offset`, `limit`, `nextOffset` | Total number of merged results and pagination |
| `items` | List of comics with the same fields as `search` (descriptions omitted by default, see [Search and detail results omit descriptions by default](headless_doc.en.md#search-and-detail-results-omit-descriptions-by-default)), plus `hits` (number of queries that hit it) and `fromCombined` (whether it came from the combined query) |
| `partial` | Returned only with `--partial`: partially matching comics, plus `matchedTags` (number of required tags matched) |

Search results are kept inside the worker process, so `--search-id` and `--resume` are useful only with the resident `service serve` worker (HTTP gateway, MCP). With a one-off CLI command, the results are gone when it exits.

```bash
# First call: returns searchId; complete is false if the budget is used up
{"args":["multi-search","全彩","连裤丝袜","处女","--scan-budget","120"]}
# Continue, or read more pages
{"args":["multi-search","--resume","<searchId>"]}
# Go to items 51–100 without contacting the comic sources again
{"args":["multi-search","--search-id","<searchId>","--offset","50"]}
```

If some sources fail, the command still returns `success`, and the reasons are in `errors` of those sources. If all sources fail and there are no results, an error code is returned under the rules of single-source search (such as `authentication_required` or `source_error`).

Through the HTTP gateway, submit it with `POST /v1/commands`, for example `{"args":["multi-search","全彩","连裤袜","--sources","[\"picacg\"]"]}`, and read the result by request ID. The command has interactive query priority and can overtake queued NAS work. After a request is canceled, no new source requests are sent. The gateway's tag filtering also applies to the `tags` field in `items`.

### Filtering a single page: `--filter`

`search`, `tags search`, and `categories get` support `--filter '["tag"]'`, which filters the page returned by this command locally in the same way as the graphical interface (with the same expansion, exclusion, and conflict checks):

```bash
./venera_netmatic --headless --json tags search ehentai female pantyhose --filter '["全彩"]'
./venera_netmatic --headless --json categories get picacg '全彩' --filter '["连裤丝袜", "-ntr"]' --page 2
./venera_netmatic --headless --json search picacg 全彩 --filter '["连裤袜"]'
```

By default only the requested page is filtered. If you need more results, the caller continues paging with the original `--page` / `--cursor` (`maxPage` and `nextCursor` are still the source's original values). In the returned `data`:

| Field | Description |
| --- | --- |
| `items` | Comics kept after filtering |
| `filter.terms` | Filter terms actually used |
| `filter.rejected` | Terms not used because of a conflict: `term`, `reason` (`sameAsBase` / `excludesBase` / `duplicate` / `contradicts`), `conflictsWith` |
| `filter.rawCount` / `filter.matched` | Number of comics on the source page / number after filtering |
| `filter.unverified` / `filter.untagged` | Number skipped because missing tags made it impossible to judge / number with no tags at all |
| `filter.tagCount` | Total number of required tags: the tags split from the current search term, tag, or category, plus the added tags (excluded tags are not counted) |
| `filter.partial` | Partially matching comics on this page, plus `matchedTags` (how many of the `tagCount` tags matched, computed the same way as "Partial match n/total" in the graphical interface; see [Partial matches](#partial-matches)) |

Spaces inside an element of the `--filter` array also separate tags. Put quotes around a tag that contains spaces, for example `--filter '["\"big breasts\""]'` or `--filter "[\"'big breasts'\"]"`.

Without `--filter`, the output is exactly the same as before.

### Scanning multiple pages

As in the graphical interface, adding any of the following options enters scan mode: starting from `--page` (or `--cursor`), source pages are read continuously and filtered locally until there are enough results, the set number of pages has been read, the source ends, or the time budget is used up.

| Option | Description | Default |
| --- | --- | --- |
| `--scan-pages N` | Maximum number of source pages read this time, 1–100 | 1 |
| `--limit N` | Strict upper limit on full matches returned this time, at most 1000 | 50 |
| `--start auto\|input\|current` | `current` keeps the current list. `auto` makes an estimate and searches the same comic source from the rarest added tag. `input` searches from the first added tag. All other conditions are verified locally | `current` |
| `--scan-budget SECONDS` | Time budget; when it is used up, returns what has been found | 240 |

```bash
./venera_netmatic --headless --json categories get picacg '全彩' --filter '["连裤丝袜","处女"]' --start auto --scan-pages 30
./venera_netmatic --headless --json tags search ehentai female pantyhose --filter '["全彩"]' --scan-pages 20 --limit 20
```

These options must be used together with `--filter`. In scan mode, `filter` also contains:

| Field | Description |
| --- | --- |
| `strategy` / `startTag` | The starting point actually used; for `auto` and `input`, the tag that was searched instead |
| `partial` / `partialTotal` | In scan mode, `partial` is sorted by number of matches and returns at most `--limit` comics; `partialTotal` is the total number of partial matches found |
| `startPage` / `scannedPages` | The first page and the number of pages actually read this time |
| `stopReason` | `limit` (enough results), `scanLimit` (read the set number of pages), `exhausted` (the source ended), `budget` (time budget used up), or `error` (failed midway; see `error` for the reason) |
| `exhausted` | Whether the source has ended |
| `nextPage` / `nextOffset` | To continue on a page-numbered source, pass both to `--page` and `--offset`. The latter is the number of matches already processed on this page |
| `nextCursor` | To continue on a cursor-based source, pass it unchanged to `--cursor`. It already includes the position within the page. It is `null` when there is no next cursor and this page has been read completely |

For example, if the first page has two matches and you set `--limit 1`, `nextPage=1` and `nextOffset=1` are returned. For the second query, keep the source, filter conditions, sorting, and starting point, and pass these two values to read the second comic.

```sh
./venera_netmatic --headless --json search picacg 全彩 --filter '["连裤袜"]' --limit 1 --page 1 --offset 1
```

Use `filter.exhausted` to tell whether everything has been read. Continuing rereads a source page that was not fully processed, so if the source reorders in real time or repeats items across pages, the caller can deduplicate by `sourceKey` and `id`.

The default execution limit of scan mode is 6 minutes. Requests to one comic source are queued and backed off as described in "Request protection" above.

## Notes

- More queries and pages give more complete results, but multiply the number of requests and make source rate limits or Cloudflare verification more likely.
- Some comic sources treat a space as "or", so the combined query may bring in results that do not fully match. If that source's list has tags, they are still verified locally.
- Search results depend on the list information that a comic source returns. For sources whose lists have no tags, verification can rely only on titles and descriptions.
- Filtering on tag and category pages with "Current page" only compares locally and sends no additional search requests. But if the added tags are rare, many source pages must be scanned to fill one page, which can also trigger rate limits.
