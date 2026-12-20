# Provider browsing

- Search → Services uses the existing regional catalog: curated services first, all remaining services in regional order.
- Open a service to load results near the bottom. All uses separate movie and TV cursors; changing media or availability resets both. A failed page can be retried in place.
- Recent Releases is bounded to one page per enabled media kind, restricted to the same provider, availability and region. It means a recent primary movie release or first TV air date (past 30 calendar days), **not** recent addition to a streaming service, a new season, or a dub.
- Compatibility: the Worker must permit the new strict provider discover pagination/date query shapes before shipping the app. Older unsuffixed first-page queries are unchanged. Do not deploy either in isolation to production.
