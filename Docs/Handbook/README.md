# Don’t Unplug That Operations Handbook

[Print all three sheets](systems-data.pdf) at actual size on A4. Each section has a PDF bookmark.

| Section | Print | Preview | Editable source |
| --- | --- | --- | --- |
| 2.1 Systems Overview | [PDF](01-systems-overview.pdf) | [PNG](01-systems-overview.png) | [HTML](01-systems-overview.html) |
| 2.2 Photo Analysis System | [PDF](02-photo-analysis.pdf) | [PNG](02-photo-analysis.png) | [HTML](02-photo-analysis.html) |
| 2.3 Guide Synchronization System | [PDF](03-guide-synchronization.pdf) | [PNG](03-guide-synchronization.png) | [HTML](03-guide-synchronization.html) |

## Source references

The sheets describe the implementation as of 12 December 2026. They do not establish device compatibility or deployment status.

- **2.1** [AppCoordinator](../../App/Sources/DontUnplugThat/AppCoordinator.swift) controls analysis, cancellation and saving. [ContentView](../../App/Sources/DontUnplugThat/ContentView.swift) supplies the control labels. The [Worker entry point](../../Cloudflare/src/index.ts) separates fixture traffic from [account services](../../Cloudflare/src/auth.ts).
- **2.2** [OnDeviceAnalyzer](../../App/Sources/DontUnplugThat/OnDeviceAnalyzer.swift) checks photo and item counts, indexes, coordinates and evidence. [GuideModels](../../Shared/Sources/DontUnplugThatShared/GuideModels.swift) defines the fields. [SetupCanvasView](../../App/Sources/DontUnplugThat/SetupCanvasView.swift) places pins. The switch and its pin coordinates are illustrative.
- **2.3** [SyncCoordinator](../../App/Sources/DontUnplugThat/SyncCoordinator.swift) handles pull order, cursor persistence and conflicts. [GuideConflictView](../../App/Sources/DontUnplugThat/GuideConflictView.swift) names the choices. [GuideSyncModels](../../Shared/Sources/DontUnplugThatShared/GuideSyncModels.swift), [photo validation](../../Cloudflare/src/photos.ts) and [sync routes](../../Cloudflare/src/sync.ts) define limits and activation. The sequence shows a successful first upload and omits acknowledgments and retries.

## Editing

Each HTML file contains both drawings as inline SVG. Keep the shared fonts directory beside the sheets. The print edition uses Liberation Serif for prose, Routed Gothic for diagrams and Letter Gothic for checklists. After editing, regenerate the PDF and PNG together, check the page’s `data-fit` value after fonts load, and refresh the combined PDF in section order.
