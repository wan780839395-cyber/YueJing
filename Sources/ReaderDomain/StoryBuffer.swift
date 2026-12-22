// Memory backstop for whole files, expanded templates and buffered model traffic.
// This is not a character, turn, token or billing limit.
enum StoryBuffer {
    static let maxBytes = 64 * 1024 * 1024
}
