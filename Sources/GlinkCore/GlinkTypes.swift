import Foundation

// MARK: - JSON Coding Helpers

public enum GlinkJSONCoding {
    /// Parses RFC3339 / ISO-8601 timestamps with or without fractional seconds.
    public static func parseISO8601(_ string: String) -> Date? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let fractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let date = try? fractionalStyle.parse(trimmed) {
            return date
        }

        let standardStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
        if let date = try? standardStyle.parse(trimmed) {
            return date
        }

        // Handle nanosecond precision (Go's time.RFC3339Nano can emit 7-9 fractional digits)
        if let dotIndex = trimmed.firstIndex(of: ".") {
            let afterDot = trimmed.index(after: dotIndex)
            var endOfFraction = afterDot
            while endOfFraction < trimmed.endIndex && trimmed[endOfFraction].isNumber {
                endOfFraction = trimmed.index(after: endOfFraction)
            }
            let fracCount = trimmed.distance(from: afterDot, to: endOfFraction)
            if fracCount > 3 {
                let prefix = trimmed[..<trimmed.index(afterDot, offsetBy: 3)]
                let suffix = trimmed[endOfFraction...]
                let truncated = String(prefix) + String(suffix)
                if let date = try? fractionalStyle.parse(truncated) {
                    return date
                }
            }
        }

        return nil
    }

    public static func formatISO8601(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: false))
    }

    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            guard let date = parseISO8601(raw) else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Invalid ISO-8601 date string: \(raw)"
                )
            }
            return date
        }
        return decoder
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(formatISO8601(date))
        }
        return encoder
    }
}

// MARK: - Generic Sendable JSON Value

public enum GlinkJSONValue: Codable, Sendable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case array([GlinkJSONValue])
    case object([String: GlinkJSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([GlinkJSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: GlinkJSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.typeMismatch(
                GlinkJSONValue.self,
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Unsupported JSON value"
                )
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .bool(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        case .null:
            try container.encodeNil()
        }
    }
}

// MARK: - Error

public struct GlinkAPIError: Error, LocalizedError, Codable, Sendable, Equatable {
    public let status: Int
    public let code: String?
    public let message: String

    public init(status: Int, code: String? = nil, message: String) {
        self.status = status
        self.code = code
        self.message = message
    }

    public var errorDescription: String? {
        message
    }

    public var isUnauthorized: Bool {
        status == 401 || code == "UNAUTHORIZED" || code == "DESKTOP_AUTH_REQUIRED"
    }

    public var isEmailMismatch: Bool {
        status == 409 && code == "EMAIL_MISMATCH"
    }

    private enum CodingKeys: String, CodingKey {
        case status
        case code
        case message = "error"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.status = try container.decodeIfPresent(Int.self, forKey: .status) ?? 0
        self.code = try container.decodeIfPresent(String.self, forKey: .code)
        self.message = try container.decodeIfPresent(String.self, forKey: .message) ?? "Request failed"
    }
}

// MARK: - Shared Entities

public struct GlinkCategory: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct GlinkAccountProfile: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let username: String
    public let email: String
    public let emailVerified: Bool?
    public let avatarUrl: String?
    public let linkedAt: Date?

    public init(
        id: String,
        name: String,
        username: String,
        email: String,
        emailVerified: Bool? = nil,
        avatarUrl: String? = nil,
        linkedAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.username = username
        self.email = email
        self.emailVerified = emailVerified
        self.avatarUrl = avatarUrl
        self.linkedAt = linkedAt
    }
}

public struct GlinkStatus: Codable, Sendable, Equatable {
    public var enabled: Bool
    public var emailVerified: Bool
    public var canReport: Bool
    public var reportingEmail: String
    public var glinkAccount: GlinkAccountProfile?
    public var unreadChangelogs: Int
    public var unseenChangelogs: Int
    public var unreadRequests: Int
    public var totalUnread: Int
    public var categories: [GlinkCategory]

    public init(
        enabled: Bool,
        emailVerified: Bool,
        canReport: Bool,
        reportingEmail: String,
        glinkAccount: GlinkAccountProfile? = nil,
        unreadChangelogs: Int,
        unseenChangelogs: Int,
        unreadRequests: Int,
        totalUnread: Int,
        categories: [GlinkCategory] = []
    ) {
        self.enabled = enabled
        self.emailVerified = emailVerified
        self.canReport = canReport
        self.reportingEmail = reportingEmail
        self.glinkAccount = glinkAccount
        self.unreadChangelogs = unreadChangelogs
        self.unseenChangelogs = unseenChangelogs
        self.unreadRequests = unreadRequests
        self.totalUnread = totalUnread
        self.categories = categories
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.enabled = try container.decode(Bool.self, forKey: .enabled)
        self.emailVerified = try container.decodeIfPresent(Bool.self, forKey: .emailVerified) ?? false
        self.canReport = try container.decodeIfPresent(Bool.self, forKey: .canReport) ?? false
        self.reportingEmail = try container.decodeIfPresent(String.self, forKey: .reportingEmail) ?? ""
        self.glinkAccount = try container.decodeIfPresent(GlinkAccountProfile.self, forKey: .glinkAccount)
        self.unreadChangelogs = try container.decodeIfPresent(Int.self, forKey: .unreadChangelogs) ?? 0
        self.unseenChangelogs = try container.decodeIfPresent(Int.self, forKey: .unseenChangelogs) ?? 0
        self.unreadRequests = try container.decodeIfPresent(Int.self, forKey: .unreadRequests) ?? 0
        self.totalUnread = try container.decodeIfPresent(Int.self, forKey: .totalUnread) ?? (unreadChangelogs + unreadRequests)
        self.categories = try container.decodeIfPresent([GlinkCategory].self, forKey: .categories) ?? []
    }
}

// MARK: - Changelogs

public struct GlinkChangelogChange: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let tag: String

    public init(id: String, title: String, tag: String) {
        self.id = id
        self.title = title
        self.tag = tag
    }
}

public struct GlinkChangelogMedia: Codable, Sendable, Equatable {
    public let url: String
    public let mimeType: String

    public init(url: String, mimeType: String) {
        self.url = url
        self.mimeType = mimeType
    }
}

public struct GlinkChangelogEntry: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let emoji: String?
    public let content: String
    public let media: [GlinkChangelogMedia]

    public init(
        id: String,
        emoji: String? = nil,
        content: String,
        media: [GlinkChangelogMedia] = []
    ) {
        self.id = id
        self.emoji = emoji
        self.content = content
        self.media = media
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.emoji = try container.decodeIfPresent(String.self, forKey: .emoji)
        self.content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        self.media = try container.decodeIfPresent([GlinkChangelogMedia].self, forKey: .media) ?? []
    }
}

public struct GlinkChangelog: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let slug: String
    public let channel: String?
    public let version: String?
    public let publishedAt: Date
    public let url: String
    public let changes: [GlinkChangelogChange]
    public let entries: [GlinkChangelogEntry]
    public var seen: Bool
    public var seenAt: Date?
    public var read: Bool
    public var readAt: Date?

    public init(
        id: String,
        title: String,
        slug: String,
        channel: String? = nil,
        version: String? = nil,
        publishedAt: Date,
        url: String,
        changes: [GlinkChangelogChange] = [],
        entries: [GlinkChangelogEntry] = [],
        seen: Bool = false,
        seenAt: Date? = nil,
        read: Bool = false,
        readAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.slug = slug
        self.channel = channel
        self.version = version
        self.publishedAt = publishedAt
        self.url = url
        self.changes = changes
        self.entries = entries
        self.seen = seen
        self.seenAt = seenAt
        self.read = read
        self.readAt = readAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.slug = try container.decode(String.self, forKey: .slug)
        self.channel = try container.decodeIfPresent(String.self, forKey: .channel)
        self.version = try container.decodeIfPresent(String.self, forKey: .version)
        self.publishedAt = try container.decode(Date.self, forKey: .publishedAt)
        self.url = try container.decode(String.self, forKey: .url)
        self.changes = try container.decodeIfPresent([GlinkChangelogChange].self, forKey: .changes) ?? []
        self.entries = try container.decodeIfPresent([GlinkChangelogEntry].self, forKey: .entries) ?? []
        self.seen = try container.decodeIfPresent(Bool.self, forKey: .seen) ?? false
        self.seenAt = try container.decodeIfPresent(Date.self, forKey: .seenAt)
        self.read = try container.decodeIfPresent(Bool.self, forKey: .read) ?? false
        self.readAt = try container.decodeIfPresent(Date.self, forKey: .readAt)
    }
}

public struct GlinkChangelogsResponse: Codable, Sendable, Equatable {
    public let changelogs: [GlinkChangelog]
    public let unseenCount: Int
    public let unreadCount: Int

    public init(changelogs: [GlinkChangelog], unseenCount: Int, unreadCount: Int) {
        self.changelogs = changelogs
        self.unseenCount = unseenCount
        self.unreadCount = unreadCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.changelogs = try container.decodeIfPresent([GlinkChangelog].self, forKey: .changelogs) ?? []
        self.unseenCount = try container.decodeIfPresent(Int.self, forKey: .unseenCount) ?? 0
        self.unreadCount = try container.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0
    }
}

// MARK: - Requests & Threads

public enum GlinkRequestStatusFilter: String, Codable, Sendable, CaseIterable, Equatable {
    case open
    case closed
    case all
}

public enum GlinkOwnerActivityKind: String, Codable, Sendable, Equatable {
    case ownerReply = "owner_reply"
    case statusChange = "status_change"
}

public struct GlinkRequestListItem: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let contentPreview: String
    public let createdAt: Date
    public var updatedAt: Date
    public var closed: Bool
    public let isPublic: Bool
    public var statusLabel: String
    public var statusColor: String?
    public let category: GlinkCategory?
    public var commentCount: Int
    public var lastCommentAt: Date?
    public var lastCommentByOwner: Bool
    public var lastStatusChangeAt: Date?
    public var lastOwnerActivityAt: Date?
    public var lastOwnerActivityKind: GlinkOwnerActivityKind?
    public var claimed: Bool
    public var seen: Bool
    public var seenAt: Date?
    public var read: Bool
    public var readAt: Date?
    public var unread: Bool
    public var unreadReason: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case contentPreview
        case createdAt
        case updatedAt
        case closed
        case isPublic = "public"
        case statusLabel
        case statusColor
        case category
        case commentCount
        case lastCommentAt
        case lastCommentByOwner
        case lastStatusChangeAt
        case lastOwnerActivityAt
        case lastOwnerActivityKind
        case claimed
        case seen
        case seenAt
        case read
        case readAt
        case unread
        case unreadReason
    }

    public init(
        id: String,
        title: String,
        contentPreview: String,
        createdAt: Date,
        updatedAt: Date,
        closed: Bool,
        isPublic: Bool = false,
        statusLabel: String,
        statusColor: String? = nil,
        category: GlinkCategory? = nil,
        commentCount: Int = 0,
        lastCommentAt: Date? = nil,
        lastCommentByOwner: Bool = false,
        lastStatusChangeAt: Date? = nil,
        lastOwnerActivityAt: Date? = nil,
        lastOwnerActivityKind: GlinkOwnerActivityKind? = nil,
        claimed: Bool = false,
        seen: Bool = false,
        seenAt: Date? = nil,
        read: Bool = false,
        readAt: Date? = nil,
        unread: Bool = false,
        unreadReason: String? = nil
    ) {
        self.id = id
        self.title = title
        self.contentPreview = contentPreview
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.closed = closed
        self.isPublic = isPublic
        self.statusLabel = statusLabel
        self.statusColor = statusColor
        self.category = category
        self.commentCount = commentCount
        self.lastCommentAt = lastCommentAt
        self.lastCommentByOwner = lastCommentByOwner
        self.lastStatusChangeAt = lastStatusChangeAt
        self.lastOwnerActivityAt = lastOwnerActivityAt
        self.lastOwnerActivityKind = lastOwnerActivityKind
        self.claimed = claimed
        self.seen = seen
        self.seenAt = seenAt
        self.read = read
        self.readAt = readAt
        self.unread = unread
        self.unreadReason = unreadReason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.contentPreview = try container.decodeIfPresent(String.self, forKey: .contentPreview) ?? ""
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.closed = try container.decodeIfPresent(Bool.self, forKey: .closed) ?? false
        self.isPublic = try container.decodeIfPresent(Bool.self, forKey: .isPublic) ?? false
        self.statusLabel = try container.decodeIfPresent(String.self, forKey: .statusLabel) ?? "Open"
        self.statusColor = try container.decodeIfPresent(String.self, forKey: .statusColor)
        self.category = try container.decodeIfPresent(GlinkCategory.self, forKey: .category)
        self.commentCount = try container.decodeIfPresent(Int.self, forKey: .commentCount) ?? 0
        self.lastCommentAt = try container.decodeIfPresent(Date.self, forKey: .lastCommentAt)
        self.lastCommentByOwner = try container.decodeIfPresent(Bool.self, forKey: .lastCommentByOwner) ?? false
        self.lastStatusChangeAt = try container.decodeIfPresent(Date.self, forKey: .lastStatusChangeAt)
        self.lastOwnerActivityAt = try container.decodeIfPresent(Date.self, forKey: .lastOwnerActivityAt)
        self.lastOwnerActivityKind = try container.decodeIfPresent(GlinkOwnerActivityKind.self, forKey: .lastOwnerActivityKind)
        self.claimed = try container.decodeIfPresent(Bool.self, forKey: .claimed) ?? false
        self.seen = try container.decodeIfPresent(Bool.self, forKey: .seen) ?? false
        self.seenAt = try container.decodeIfPresent(Date.self, forKey: .seenAt)
        self.read = try container.decodeIfPresent(Bool.self, forKey: .read) ?? false
        self.readAt = try container.decodeIfPresent(Date.self, forKey: .readAt)
        self.unread = try container.decodeIfPresent(Bool.self, forKey: .unread) ?? false
        self.unreadReason = try container.decodeIfPresent(String.self, forKey: .unreadReason)
    }
}

public struct GlinkRequestsResponse: Codable, Sendable, Equatable {
    public let requests: [GlinkRequestListItem]
    public let unreadCount: Int

    public init(requests: [GlinkRequestListItem], unreadCount: Int) {
        self.requests = requests
        self.unreadCount = unreadCount
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.requests = try container.decodeIfPresent([GlinkRequestListItem].self, forKey: .requests) ?? []
        self.unreadCount = try container.decodeIfPresent(Int.self, forKey: .unreadCount) ?? 0
    }
}

public struct GlinkAttachment: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let url: String
    public let mimeType: String

    public let requiresAuth: Bool?
    public let fileSize: Int?

    public init(id: String, url: String, mimeType: String, requiresAuth: Bool? = nil, fileSize: Int? = nil) {
        self.requiresAuth = requiresAuth
        self.fileSize = fileSize
        self.id = id
        self.url = url
        self.mimeType = mimeType
    }
}

public struct GlinkRequestEvent: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let event: String
    public let createdAt: Date
    public let byOwner: Bool

    public init(id: String, event: String, createdAt: Date, byOwner: Bool) {
        self.id = id
        self.event = event
        self.createdAt = createdAt
        self.byOwner = byOwner
    }
}

public enum GlinkCommentAuthorKind: String, Codable, Sendable, Equatable {
    case guest
    case owner
    case user
}

public struct GlinkCommentAuthor: Codable, Sendable, Equatable {
    public let kind: GlinkCommentAuthorKind
    public let name: String?
    public let avatarUrl: String?

    public init(kind: GlinkCommentAuthorKind, name: String? = nil, avatarUrl: String? = nil) {
        self.kind = kind
        self.name = name
        self.avatarUrl = avatarUrl
    }
}

public struct GlinkComment: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let text: String
    public let createdAt: Date
    public let author: GlinkCommentAuthor
    public let images: [GlinkAttachment]
    public let mine: Bool?

    public init(
        id: String,
        text: String,
        createdAt: Date,
        author: GlinkCommentAuthor,
        images: [GlinkAttachment] = [],
        mine: Bool? = nil
    ) {
        self.id = id
        self.text = text
        self.createdAt = createdAt
        self.author = author
        self.images = images
        self.mine = mine
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.text = try container.decode(String.self, forKey: .text)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.author = try container.decode(GlinkCommentAuthor.self, forKey: .author)
        self.mine = try container.decodeIfPresent(Bool.self, forKey: .mine)
        self.images = try container.decodeIfPresent([GlinkAttachment].self, forKey: .images) ?? []
    }
}

public struct GlinkThread: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let content: String
    public let createdAt: Date
    public var updatedAt: Date
    public var locked: Bool?
    public var closed: Bool
    public let isPublic: Bool
    public var statusLabel: String
    public var statusColor: String?
    public var claimed: Bool
    public let category: GlinkCategory?
    public let images: [GlinkAttachment]
    public var events: [GlinkRequestEvent]
    public var comments: [GlinkComment]
    public var seen: Bool
    public var seenAt: Date?
    public var read: Bool
    public var readAt: Date?
    public var unread: Bool
    public var unreadReason: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case content
        case createdAt
        case updatedAt
        case locked
        case closed
        case isPublic = "public"
        case statusLabel
        case statusColor
        case claimed
        case category
        case images
        case events
        case comments
        case seen
        case seenAt
        case read
        case readAt
        case unread
        case unreadReason
    }

    public init(
        id: String,
        title: String,
        content: String,
        createdAt: Date,
        updatedAt: Date,
        closed: Bool,
        isPublic: Bool = false,
        statusLabel: String,
        statusColor: String? = nil,
        claimed: Bool = false,
        category: GlinkCategory? = nil,
        images: [GlinkAttachment] = [],
        events: [GlinkRequestEvent] = [],
        comments: [GlinkComment] = [],
        seen: Bool = false,
        seenAt: Date? = nil,
        read: Bool = false,
        readAt: Date? = nil,
        unread: Bool = false,
        unreadReason: String? = nil
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.closed = closed
        self.isPublic = isPublic
        self.statusLabel = statusLabel
        self.statusColor = statusColor
        self.claimed = claimed
        self.category = category
        self.images = images
        self.events = events
        self.comments = comments
        self.seen = seen
        self.seenAt = seenAt
        self.read = read
        self.readAt = readAt
        self.unread = unread
        self.unreadReason = unreadReason
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.content = try container.decodeIfPresent(String.self, forKey: .content) ?? ""
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        self.locked = try container.decodeIfPresent(Bool.self, forKey: .locked)
        self.closed = try container.decodeIfPresent(Bool.self, forKey: .closed) ?? false
        self.isPublic = try container.decodeIfPresent(Bool.self, forKey: .isPublic) ?? false
        self.statusLabel = try container.decodeIfPresent(String.self, forKey: .statusLabel) ?? "Open"
        self.statusColor = try container.decodeIfPresent(String.self, forKey: .statusColor)
        self.claimed = try container.decodeIfPresent(Bool.self, forKey: .claimed) ?? false
        self.category = try container.decodeIfPresent(GlinkCategory.self, forKey: .category)
        self.images = try container.decodeIfPresent([GlinkAttachment].self, forKey: .images) ?? []
        self.events = try container.decodeIfPresent([GlinkRequestEvent].self, forKey: .events) ?? []
        self.comments = try container.decodeIfPresent([GlinkComment].self, forKey: .comments) ?? []
        self.seen = try container.decodeIfPresent(Bool.self, forKey: .seen) ?? false
        self.seenAt = try container.decodeIfPresent(Date.self, forKey: .seenAt)
        self.read = try container.decodeIfPresent(Bool.self, forKey: .read) ?? false
        self.readAt = try container.decodeIfPresent(Date.self, forKey: .readAt)
        self.unread = try container.decodeIfPresent(Bool.self, forKey: .unread) ?? false
        self.unreadReason = try container.decodeIfPresent(String.self, forKey: .unreadReason)
    }
}

public struct GlinkCreatedRequest: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let content: String
    public let createdAt: Date
    public let updatedAt: Date
    public let isPublic: Bool
    public let approved: Bool
    public let closed: Bool
    public let locked: Bool
    public let deletedAt: Date?
    public let projectId: String
    public let requestCategoryId: String?
    public let roadmapEntryId: String?
    public let category: GlinkCategory?
    public let statusLabel: String
    public let claimed: Bool

    private enum CodingKeys: String, CodingKey {
        case id
        case title
        case content
        case createdAt
        case updatedAt
        case isPublic = "public"
        case approved
        case closed
        case locked
        case deletedAt
        case projectId
        case requestCategoryId
        case roadmapEntryId
        case category
        case statusLabel
        case claimed
    }

    public init(
        id: String,
        title: String,
        content: String,
        createdAt: Date,
        updatedAt: Date,
        isPublic: Bool = false,
        approved: Bool = false,
        closed: Bool = false,
        locked: Bool = false,
        deletedAt: Date? = nil,
        projectId: String,
        requestCategoryId: String? = nil,
        roadmapEntryId: String? = nil,
        category: GlinkCategory? = nil,
        statusLabel: String = "Open",
        claimed: Bool = false
    ) {
        self.id = id
        self.title = title
        self.content = content
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isPublic = isPublic
        self.approved = approved
        self.closed = closed
        self.locked = locked
        self.deletedAt = deletedAt
        self.projectId = projectId
        self.requestCategoryId = requestCategoryId
        self.roadmapEntryId = roadmapEntryId
        self.category = category
        self.statusLabel = statusLabel
        self.claimed = claimed
    }
}

public struct GlinkCreateRequestInput: Codable, Sendable, Equatable {
    public let title: String
    public let content: String
    public let categoryId: String?
    public let imageIds: [String]?
    public let meta: [String: GlinkJSONValue]?
    public let emailProof: String?

    public init(
        title: String,
        content: String,
        categoryId: String? = nil,
        imageIds: [String]? = nil,
        meta: [String: GlinkJSONValue]? = nil,
        emailProof: String? = nil
    ) {
        self.title = title
        self.content = content
        self.categoryId = categoryId
        self.imageIds = imageIds
        self.meta = meta
        self.emailProof = emailProof
    }
}

// MARK: - Uploads

public struct GlinkUploadInitResponse: Codable, Sendable, Equatable {
    public let imageId: String
    public let uploadUrl: String
    public let publicUrl: String

    public init(imageId: String, uploadUrl: String, publicUrl: String) {
        self.imageId = imageId
        self.uploadUrl = uploadUrl
        self.publicUrl = publicUrl
    }
}

public struct GlinkUploadedAttachment: Codable, Sendable, Identifiable, Equatable {
    public var id: String { imageId }
    public let imageId: String
    public let publicUrl: String
    public let fileName: String
    public let mimeType: String
    public let fileSize: Int

    public init(
        imageId: String,
        publicUrl: String,
        fileName: String,
        mimeType: String,
        fileSize: Int
    ) {
        self.imageId = imageId
        self.publicUrl = publicUrl
        self.fileName = fileName
        self.mimeType = mimeType
        self.fileSize = fileSize
    }
}

// MARK: - Email Verification & Desktop Auth

public struct GlinkVerifyStart: Codable, Sendable, Equatable {
    public let challengeId: String
    public let expiresAt: Date
    public let resendAfterSeconds: Int

    public init(challengeId: String, expiresAt: Date, resendAfterSeconds: Int) {
        self.challengeId = challengeId
        self.expiresAt = expiresAt
        self.resendAfterSeconds = resendAfterSeconds
    }
}

public struct GlinkVerifyConfirm: Codable, Sendable, Equatable {
    public let verified: Bool
    public let email: String
    public let emailProof: String
    public let expiresAt: Date

    public init(verified: Bool, email: String, emailProof: String, expiresAt: Date) {
        self.verified = verified
        self.email = email
        self.emailProof = emailProof
        self.expiresAt = expiresAt
    }
}

public struct GlinkDesktopAuthSession: Codable, Sendable, Equatable {
    public let token: String
    public let expiresAt: Date
    public let email: String
    public let ownerId: String

    public init(token: String, expiresAt: Date, email: String, ownerId: String) {
        self.token = token
        self.expiresAt = expiresAt
        self.email = email
        self.ownerId = ownerId
    }
}

// MARK: - Desktop System-Browser OAuth

public struct GlinkDesktopOAuthStart: Codable, Sendable, Equatable {
    public let authorizeUrl: String
    public let pollToken: String
    public let expiresAt: Date

    public init(authorizeUrl: String, pollToken: String, expiresAt: Date) {
        self.authorizeUrl = authorizeUrl
        self.pollToken = pollToken
        self.expiresAt = expiresAt
    }
}

public enum GlinkDesktopOAuthPollStatus: Codable, Sendable, Equatable {
    case pending
    case completed
    case failed
    case unknown(String)

    public var rawValue: String {
        switch self {
        case .pending:
            return "pending"
        case .completed:
            return "completed"
        case .failed:
            return "failed"
        case .unknown(let value):
            return value
        }
    }

    public init(rawValue: String) {
        switch rawValue {
        case "pending":
            self = .pending
        case "completed":
            self = .completed
        case "failed":
            self = .failed
        default:
            self = .unknown(rawValue)
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self.init(rawValue: raw)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public struct GlinkDesktopOAuthPoll: Codable, Sendable, Equatable {
    public let status: GlinkDesktopOAuthPollStatus
    public let account: GlinkAccountProfile?
    public let error: String?

    public init(
        status: GlinkDesktopOAuthPollStatus,
        account: GlinkAccountProfile? = nil,
        error: String? = nil
    ) {
        self.status = status
        self.account = account
        self.error = error
    }
}

// MARK: - 2-Way Claim Handshake

public struct GlinkClaimableRequest: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let title: String
    public let createdAt: Date
    public let category: GlinkCategory?
    public let sourceApp: String

    public init(
        id: String,
        title: String,
        createdAt: Date,
        category: GlinkCategory? = nil,
        sourceApp: String = ""
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.category = category
        self.sourceApp = sourceApp
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.category = try container.decodeIfPresent(GlinkCategory.self, forKey: .category)
        self.sourceApp = try container.decodeIfPresent(String.self, forKey: .sourceApp) ?? ""
    }
}

public struct GlinkClaimHandoff: Codable, Sendable, Equatable {
    public let handoffToken: String
    public let claimUrl: String
    public let expiresAt: Date
    public let email: String
    public let claimableCount: Int
    public let requests: [GlinkClaimableRequest]

    public init(
        handoffToken: String,
        claimUrl: String,
        expiresAt: Date,
        email: String,
        claimableCount: Int,
        requests: [GlinkClaimableRequest] = []
    ) {
        self.handoffToken = handoffToken
        self.claimUrl = claimUrl
        self.expiresAt = expiresAt
        self.email = email
        self.claimableCount = claimableCount
        self.requests = requests
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.handoffToken = try container.decode(String.self, forKey: .handoffToken)
        self.claimUrl = try container.decode(String.self, forKey: .claimUrl)
        self.expiresAt = try container.decode(Date.self, forKey: .expiresAt)
        self.email = try container.decode(String.self, forKey: .email)
        self.claimableCount = try container.decodeIfPresent(Int.self, forKey: .claimableCount) ?? 0
        self.requests = try container.decodeIfPresent([GlinkClaimableRequest].self, forKey: .requests) ?? []
    }
}

public struct GlinkClaimPreview: Codable, Sendable, Equatable {
    public let email: String
    public let sourceApp: String
    public let projectName: String
    public let expiresAt: Date
    public let requests: [GlinkClaimableRequest]

    public init(
        email: String,
        sourceApp: String,
        projectName: String,
        expiresAt: Date,
        requests: [GlinkClaimableRequest] = []
    ) {
        self.email = email
        self.sourceApp = sourceApp
        self.projectName = projectName
        self.expiresAt = expiresAt
        self.requests = requests
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.email = try container.decode(String.self, forKey: .email)
        self.sourceApp = try container.decodeIfPresent(String.self, forKey: .sourceApp) ?? ""
        self.projectName = try container.decodeIfPresent(String.self, forKey: .projectName) ?? ""
        self.expiresAt = try container.decode(Date.self, forKey: .expiresAt)
        self.requests = try container.decodeIfPresent([GlinkClaimableRequest].self, forKey: .requests) ?? []
    }
}

public struct GlinkClaimConfirmResult: Codable, Sendable, Equatable {
    public let claimedCount: Int
    public let dismissedCount: Int
    public let claimedIds: [String]
    public let dismissedIds: [String]

    public init(
        claimedCount: Int,
        dismissedCount: Int,
        claimedIds: [String] = [],
        dismissedIds: [String] = []
    ) {
        self.claimedCount = claimedCount
        self.dismissedCount = dismissedCount
        self.claimedIds = claimedIds
        self.dismissedIds = dismissedIds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.claimedCount = try container.decodeIfPresent(Int.self, forKey: .claimedCount) ?? 0
        self.dismissedCount = try container.decodeIfPresent(Int.self, forKey: .dismissedCount) ?? 0
        self.claimedIds = try container.decodeIfPresent([String].self, forKey: .claimedIds) ?? []
        self.dismissedIds = try container.decodeIfPresent([String].self, forKey: .dismissedIds) ?? []
    }
}

// MARK: - Basic Action Responses

public struct GlinkOkResponse: Codable, Sendable, Equatable {
    public let ok: Bool

    public init(ok: Bool) {
        self.ok = ok
    }
}

public struct GlinkOkCountResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let count: Int

    public init(ok: Bool, count: Int) {
        self.ok = ok
        self.count = count
    }
}

public struct GlinkCloseReopenResponse: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let closed: Bool

    public init(id: String, closed: Bool) {
        self.id = id
        self.closed = closed
    }
}

// MARK: - Embeds

public enum GlinkEmbedKind: String, Codable, Sendable, Equatable {
    case widget
    case createRequest = "create-request"
    case changelogSummary = "changelog-summary"
    case versionSummary = "version-summary"
}

public enum GlinkEmbedTheme: String, Codable, Sendable, Equatable {
    case light
    case dark
}

public struct GlinkEmbedURLOptions: Sendable, Equatable {
    public let kind: GlinkEmbedKind
    public let theme: GlinkEmbedTheme?
    public let backgroundColor: String?
    public let slug: String?
    public let version: String?
    public let versionFrom: String?
    public let versionTo: String?
    public let contentOnly: Bool?
    public let authenticated: Bool?
    public let activationId: String?

    public init(
        kind: GlinkEmbedKind,
        theme: GlinkEmbedTheme? = nil,
        backgroundColor: String? = nil,
        slug: String? = nil,
        version: String? = nil,
        versionFrom: String? = nil,
        versionTo: String? = nil,
        contentOnly: Bool? = nil,
        authenticated: Bool? = nil,
        activationId: String? = nil
    ) {
        self.kind = kind
        self.theme = theme
        self.backgroundColor = backgroundColor
        self.slug = slug
        self.version = version
        self.versionFrom = versionFrom
        self.versionTo = versionTo
        self.contentOnly = contentOnly
        self.authenticated = authenticated
        self.activationId = activationId
    }
}

public struct GlinkEmbedURLResponse: Codable, Sendable, Equatable {
    public let url: String
    public let expiresAt: Date?

    public init(url: String, expiresAt: Date? = nil) {
        self.url = url
        self.expiresAt = expiresAt
    }
}
