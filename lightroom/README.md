# Stack Helper for Lightroom Classic

Version 0.13.0 finds versions using matching capture timestamps, camera identity, and capture settings. Groups of two or more are supported; general filename differences do not prevent matching. This plugin is independent of the website in this repository. The display name is now **Stack Helper**; all five commands use that name. The existing `PairStack.lrplugin` folder and toolkit identifier remain to preserve the installed registration and preferences. Restart Lightroom after updating to refresh the menus.

## Install and run

Add the complete `PairStack.lrplugin` folder in Lightroom Classic's File → Plug-in Manager. After updating existing script files, click Reload Plug-in or restart Lightroom. When new script files are added, fully restart Lightroom; Reload Plug-in alone can leave its script inventory stale.

Choose Library Grid and **All Photographs** or one folder, select your photos, then run **Stack Helper: Find and stack matching photos…** under Library → Plug-in Extras or File → Plug-in Extras. Keep **Exact capture timestamp** selected, review the preview, and click Stack Photos. All Photographs can span folders; each stack stays within one folder. Collections and Previous Import are unsupported.

Highest-rated-on-top is enabled by default, with RAW/non-RAW preference breaking ties. Each compatible group becomes one stack. The preview lists every member. Below-top ratings can stay unchanged, match the top, or receive a fixed 0–5 stars. Fixed ratings never reorder the stack. Exact timestamp matching is the default; whole-second matching is optional. Capture-metadata checks apply to either choice.

Videos, virtual copies, missing timestamps, single unmatched photos, and groups containing already-stacked photos are skipped. Matching considers selected photos only. A JPEG sidecar must be a separate catalog entry to be included.

Rating existing stacks is handled by **Stack Helper: Set ratings within stacks…** (see below); it replaced the separate "Rate photos below the top" menu item in 0.12.0.

## Capture matching

Camera models must match, and camera serials must agree when both are known. Each pair of members needs at least three shared matching settings among shutter speed, aperture, ISO, and focal length; all settings present in both must agree. Missing metadata is unknown, never a match. Stripped downloads are skipped even when their timestamps coincide. Conflicting profiles form separate stacks where possible; ambiguous members are excluded without bridging different originals.

Renamed edits, crops, resized versions, and denoised files can match when they retain capture metadata. General filename similarity, Adobe document IDs, image content, dimensions, file size, software, and ratings are not matching criteria. When both filenames start with `YYYY-MM-DD HH-MM-SS SSSS`, the full date/time/four-digit subsecond prefix must agree; trailing qualifiers are ignored. If either name follows another convention, metadata decides. The safeguard also applies to reviews and joins, even in whole-second mode. RAW files are not required. The preview shows every member's capture evidence and skipped-photo reasons. Groups with multiple RAWs are flagged for review because burst frames can share all compared metadata.

You can keep working in **All Photographs**. The plugin never switches sources or moves files. Lightroom's folder-stack restriction still means each resulting stack's members must reside in one folder.

## Review stacks and find additions

Select stacks and unstacked photos, then run **Stack Helper: Review stacks and find join candidates…**. Any selected stack member includes the complete folder stack, including hidden members. Only stacks represented in the selection are checked/used as targets; only selected unstacked photos can be suggested as additions.

Only stacks with break/add recommendations enter the review queue. The header shows remaining stacks to break, remaining stacks to add to, and approved/skipped counts. Review one stack at a time with up to **six thumbnails, three across horizontally**, and each photo's metadata. Cards prominently show **file type**, **star icons and rating**, and **expected final position**. Red borders identify RAW/DNG and yellow borders identify non-RAW. A four-photo result shows Top/1, Middle/2, Middle/3, Bottom/4. Split families are numbered separately; unmatched members show Unstacked. Position previews update when choosing additions. Lightroom may reorder members below Top; these positions describe the proposed order. The display does not change catalog color labels or ratings. Larger groups have Previous/Next Photos controls. Previous/Next Stack and the stack menu let you navigate pending recommendations.

**Recommend Breaking** explains conflicts and compatible subgroups. **Approve Breaking** immediately unstacks that group and regroups compatible families; unmatched members remain unstacked. Its former top remains on top of its compatible family, and other subgroup tops follow the stacking preferences. **Recommend Adding** shows candidates beside the full target stack. **Approve Adding** immediately adds the chosen candidate(s), preserving its top. A candidate must match every existing member; ambiguous targets and conflicting alternatives require an individual choice.

After a successful approval, only the changed photos are reread; matching candidates and targets in the affected folder/timestamp neighborhoods are reconsidered using cached snapshots. Other analyzed stacks retain their results. Recommendation numbers stay fixed, completed items leave the queue, and the review advances to the next pending item. Remaining individual additions stay on their current target; newly discovered recommendations append to the queue. Failed or partial actions trigger a full refresh of the original scope. Live metadata and membership are still checked before every approved action. Start a new review to include unrelated catalog edits made during browsing. **Skip Stack** defers the displayed recommendation for this run without a catalog change; starting another review includes it again. **Close Review** finishes without a bulk action. Ratings stay unchanged. Completed actions remain after closing/cancellation/errors; Lightroom Undo reverses individual actions. Approval requires macOS and All Photographs or one folder; thumbnail analysis also works on Windows. See guide 06.

## Check and correct stack rating order

The fourth command, **Stack Helper: Check and correct stack rating order…**, audits complete selected stacks, including hidden members. It previews current and proposed positions and offers **Apply Rating Order** on macOS in All Photographs or one folder. Highest stars go on top and lowest stars on the bottom; every position follows descending ratings. Equal-rated photos keep their relative order. Ratings and membership stay unchanged.

Corrections use native Move to Top of Stack operations, verifying each intermediate order and the final complete order. Collapsed stacks expand for moving members and collapse again after success. No unstacking/regrouping occurs. Windows and other sources can check the report. Completed moves remain after a failure/cancellation; rerun to check current order or use Undo for individual actions. See guide 07. **Restart Lightroom to load the newly added command script.** New native ordering actions have automated regression coverage but have not been tested on the live catalog this session.

## Set ratings and flag order (0.12.0)

**Stack Helper: Set ratings within stacks…** works on existing stacks (any selected member includes the whole stack, hidden members too, and the actual top is preserved). Choose one rule: **Raise photos below the top to the top photo's rating** or **Raise every photo to the stack's highest rating** (both only ever raise, so a photo already rated above the top keeps its rating in the first option), **Set photos below the top to exactly the top photo's rating**, or **Set photos below the top to a fixed 0–5 star rating** (both can lower). The top photo changes only in the highest-rating option. The preview lists every change as old → new stars; the write is validated against the live ratings and stack membership first and is a single Undo step. It works on macOS and Windows and never moves photos.

**Stack Helper: Move flagged to top / rejected to bottom…** reorders existing stacks: **flagged to top**, **rejected to bottom**, or **both**. Photos keep their relative order within each group (flagged, neutral, rejected), so several flagged photos stay together in their current order. Ratings, flags, and membership are unchanged. It reuses the verified Move to Top of Stack mechanism of the rating-order command, so it needs macOS and All Photographs or one folder, and collapsed stacks are expanded and re-collapsed. See guide 08. **Restart Lightroom to register the two new command scripts.** Like the rating-order command, the native moves have regression coverage with SDK test doubles but have not been tested in a live catalog.

## Zero-subsecond name check (0.13.0)

Some cameras record no subseconds, so every frame of a burst has the same capture time and can be stacked together by mistake. In **Stack Helper: Review stacks and find join candidates…**, the checkbox **Check stacks with zero-subsecond capture times by file name** (on by default, remembered) compares file names for photos whose catalog capture time has no fractional second. Names carry evidence only when they contain a frame number (`DSC_1234`, `IMG_0042`, `P1010234`, ignoring prefixes, edit suffixes, extensions, and date text) or a full timestamp (`YYYY-MM-DD HH-MM-SS ssss`, `YYYYMMDD_HHMMSS`). `DSC_1234.NEF`, `DSC_1234-Enhanced-NR.dng`, and `_DSC1234.jpg` are the same photo; `DSC_1234` and `DSC_1235` are different. If the names in a stack suggest different photos, the stack is recommended for breaking with the usual preview; approval separates it into one stack per name (members whose names give no evidence stay unstacked, as with other ambiguous evidence). Names with no recognizable frame number or timestamp never trigger a recommendation, and photos with a real subsecond are not name-checked. The same rule keeps differently named unstacked photos from being suggested as additions. Nothing changes until you approve; ratings stay unchanged.

## Automation and validation

Automatic stacking requires macOS, English Lightroom menus, and the requested Accessibility/Automation permissions. Keep Lightroom foreground and its source/selection stable. The plugin stays in the current source, selects the complete group with the chosen top active, invokes Photo → Stacking → Group into Stack, and verifies every resulting member and the top before rating. Completed actions remain after cancellation or errors; Lightroom Undo reverses individual actions.

The previous two-photo version was reported to work on thousands of photos. Version 0.12.0 passes 273 automated tests. The tests include collapsed-stack approvals and six-thumbnail review paging. Immediate actions have regression tests for membership, source/capture changes, failed commands, verification, partial completion, incremental analysis compared with full audits, retained numbering, and navigation after approvals. The installed 0.8.0 layout, navigation, and Skip were checked in Lightroom without approving live stack changes. SDK test doubles do not prove real Lightroom UI timing. Review Unstack selects only the current top; Add selects the top plus new photos, retaining hidden existing members. Both verify the full resulting membership.

```sh
lua lightroom/tests/run.lua
find lightroom -name '*.lua' -exec luac -p {} \;
osacompile -o /tmp/PairStack-menu-test.scpt lightroom/PairStack.lrplugin/StackMenu.applescript
```

See the seven plain-text files in `PairStack.lrplugin/Documentation` for settings, workflows, troubleshooting, and technical details.

Version 0.8.1 waits for menu readiness during review approvals and regrouping.
Readiness probes are read-only and revalidate the catalog selection and data;
actual clicks are never retried. Native errors now include their original
text, command, and affected photo IDs rather than generic permission advice.

Version 0.9.1 uses wider cards, two-line filenames, and taller 200-pixel
thumbnail frames. Scroll the photo area for the second row. Pixel dimensions
and file size appear first below each thumbnail; serial numbers are hidden
from the cards while remaining part of matching.
