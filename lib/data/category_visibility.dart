// Effective category visibility for a source.
//
// The user hides individual categories in Source settings. A provider can add
// a **new** category later; a plain hidden set cannot describe it, because an
// id that was never seen cannot be in that set. Once the user has hidden
// anything, the categories they left visible therefore also become an
// allowlist: a category id that is not in it is treated as hidden.
//
// Pure helpers so the rule is pinned without a provider, a database or a
// widget tree.

/// The category ids that are **not** visible for the current category list.
///
/// [visible] is the allowlist recorded when the user configured hiding; null
/// means "no allowlist" (nothing was hidden yet, so every category is visible).
/// [currentIds] is what the provider currently offers. A category in
/// [currentIds] that the allowlist does not name is new and stays hidden.
Set<String> effectiveHiddenCategoryIds({
  required Set<String> hidden,
  required Set<String>? visible,
  required Iterable<String> currentIds,
}) {
  if (visible == null) return {...hidden};
  return <String>{
    ...hidden,
    for (final id in currentIds)
      if (!visible.contains(id)) id,
  };
}

/// The category ids visible among [currentIds] after [hidden] is applied.
///
/// Used when persisting a new allowlist after a settings change: the allowlist
/// is exactly "what the user can see now", so a category added later (absent
/// from both lists) reads as hidden.
Set<String> categoryAllowlistFor({
  required Set<String> hidden,
  required Iterable<String> currentIds,
}) => <String>{
  for (final id in currentIds)
    if (!hidden.contains(id)) id,
};

/// Whether a single category is hidden under the same rule.
///
/// The set form is used where a whole list is filtered; this is for one
/// category whose full list is not loaded (a cross-source favourite preview,
/// for example).
bool isCategoryHidden({
  required Set<String> hidden,
  required Set<String>? visible,
  required String id,
}) =>
    hidden.contains(id) || (visible != null && !visible.contains(id));
