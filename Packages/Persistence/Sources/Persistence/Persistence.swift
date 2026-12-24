/// Persistence: manifest reads, atomic writes, the SQLite catalog index and schema migrations (plan §7, §8). The manifest is the source of truth; the catalog is a rebuildable index plus references.
///
/// Phase 1 scaffold: this module exists so the project builds end to end.
/// Its implementation lands in the roadmap phase named above (plan §18).
public enum PersistenceModule {}
