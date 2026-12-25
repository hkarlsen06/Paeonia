/// What the composer's field held before an edit started, put back when the edit ends for any reason.
struct ThreadChatEditDraft {
    private var beforeEdit: String?

    /// The field's text once an edit of a message with `body` starts, or ends when `body` is nil.
    mutating func text(editing body: String?, over current: String) -> String {
        guard let body else {
            defer { beforeEdit = nil }
            return beforeEdit ?? ""
        }
        if beforeEdit == nil { beforeEdit = current }
        return body
    }
}
