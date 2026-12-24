/// Application services: commands, per-VM serialization of conflicting operations, progress and cancellation (plan §8). Owns intent and operation ordering; the UI calls into this layer and never talks to the backend directly.
///
/// Phase 1 scaffold: this module exists so the project builds end to end.
/// Its implementation lands in the roadmap phase named above (plan §18).
public enum ApplicationModule {}
