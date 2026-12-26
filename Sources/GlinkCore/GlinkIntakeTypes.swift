import Foundation

public struct GlinkDigest: Decodable, Sendable, Equatable {
    public enum Direction: String, Decodable, Sendable {
        case initial, current, downgrade, upgrade
    }

    public struct Change: Decodable, Identifiable, Sendable, Equatable {
        public let id: String
        public let title: String
        public let tag: String
        public let changelogId: String
        public let version: String
        public let publishedAt: Date
        public let url: String
    }

    public struct Groups: Decodable, Sendable, Equatable {
        public let features: [Change]
        public let improvements: [Change]
        public let bugFixes: [Change]
        public let other: [Change]
    }

    public let direction: Direction
    public let fromVersion: String
    public let toVersion: String?
    public let channel: String?
    public let releaseCount: Int
    public let title: String
    public let groups: Groups
    public let releases: [GlinkChangelog]

    public var shouldPresent: Bool { direction == .upgrade && releaseCount > 0 }
}

public struct GlinkIntakeStatus: Decodable, Sendable {
    public struct Latest: Decodable, Sendable {
        public let id: String
        public let title: String
        public let version: String?
        public let channel: String
        public let publishedAt: Date
        public let url: String
    }

    public let channel: String?
    public let since: String?
    public let checkedAt: String
    public let unreadCount: Int
    public let unreadChangelogs: Int
    public let unreadReplies: Int?
    public let latest: Latest?

    var status: GlinkStatus {
        GlinkStatus(
            enabled: true, emailVerified: false, canReport: true, reportingEmail: "",
            unreadChangelogs: unreadChangelogs, unseenChangelogs: unreadChangelogs,
            unreadRequests: unreadReplies ?? 0, totalUnread: unreadCount
        )
    }
}

public struct GlinkClaimLink: Decodable, Sendable {
    public let claimUrl: URL
    public let claimExpiresAt: Date
    // Absolute expiry is server time. Measure the one-hour lifetime locally.
    private let receivedAt = ContinuousClock.now
    private enum CodingKeys: String, CodingKey { case claimUrl, claimExpiresAt }

    public var needsRefresh: Bool {
        receivedAt.duration(to: .now) >= .seconds(3600)
    }
}

public struct GlinkSubmission: Decodable, Sendable {
    public let report: GlinkReport
    public let link: GlinkClaimLink
    public var claimUrl: URL { link.claimUrl }
    public var claimExpiresAt: Date { link.claimExpiresAt }

    private enum CodingKeys: String, CodingKey { case report }

    public init(from decoder: Decoder) throws {
        report = try decoder.container(keyedBy: CodingKeys.self).decode(GlinkReport.self, forKey: .report)
        link = try GlinkClaimLink(from: decoder)
    }
}

public struct GlinkReports: Decodable, Sendable {
    public let reports: [GlinkReport]
    public let nextCursor: String?
}

public struct GlinkReport: Decodable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let content: String?
    public let contentPreview: String?
    public let `public`: Bool?
    public let status: String
    public let statusColor: String?
    public let closed: Bool
    public let locked: Bool
    public let category: GlinkCategory?
    public let claimed: Bool?
    public let commentCount: Int
    public let lastOwnerReplyAt: Date?
    public let createdAt: Date
    public let updatedAt: Date?
    public let comments: [GlinkReportComment]?
    public let attachments: [GlinkAttachment]?

    func listItem(since: Date?) -> GlinkRequestListItem {
        let unread = since.map { (lastOwnerReplyAt ?? .distantPast) > $0 } ?? false
        return GlinkRequestListItem(
            id: id, title: title, contentPreview: contentPreview ?? String((content ?? "").prefix(280)),
            createdAt: createdAt, updatedAt: updatedAt ?? createdAt, closed: closed, isPublic: self.public ?? false,
            statusLabel: status, statusColor: statusColor, category: category, commentCount: commentCount,
            lastOwnerActivityAt: lastOwnerReplyAt, claimed: claimed ?? false, unread: unread
        )
    }

    var thread: GlinkThread {
        var result = GlinkThread(
            id: id, title: title, content: content ?? "", createdAt: createdAt, updatedAt: updatedAt ?? createdAt,
            closed: closed, isPublic: self.public ?? false, statusLabel: status, statusColor: statusColor,
            claimed: claimed ?? false, category: category, images: attachments ?? [],
            comments: comments?.map(\.comment) ?? [], seen: true
        )
        result.locked = locked
        return result
    }
}

public struct GlinkReportComment: Decodable, Sendable, Identifiable {
    public struct Author: Decodable, Sendable {
        public let kind: String
        public let name: String?
        public let avatarUrl: String?
    }
    public let id: String
    public let text: String
    public let createdAt: Date
    public let mine: Bool
    public let author: Author
    public let attachments: [GlinkAttachment]

    var comment: GlinkComment {
        let kind = GlinkCommentAuthorKind(rawValue: author.kind) ?? (mine ? .guest : .user)
        return GlinkComment(
            id: id, text: text, createdAt: createdAt,
            author: GlinkCommentAuthor(kind: kind, name: author.name, avatarUrl: author.avatarUrl),
            images: attachments, mine: mine
        )
    }
}
