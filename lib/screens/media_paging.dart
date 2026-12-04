/// Whether a media snapshot has anything more to load.
///
/// Two different kinds of "more" live behind one gesture:
///
/// * [hasMore] — the next **provider page**. This is the `As provided` sort,
///   where the source owns paging and only its fetched pages are cached.
/// * [hasMoreItems] — the next **cached window**. Every other sort fetches the
///   whole catalogue first (so it can order it globally) and reads it back a
///   window at a time (`LibraryRepository.kMediaWindow`).
///
/// The scroll/fill path used to ask only the first, so the default
/// release-date order stopped after its first cached window on every touch
/// device - the reported "shows 240, the server has 2000+". The D-pad path
/// (`_mediaLoadMore`) always asked both, which is why the same catalogue kept
/// paging on a television.
bool mediaSnapshotHasMore({
  required bool hasMore,
  required bool hasMoreItems,
}) => hasMore || hasMoreItems;
