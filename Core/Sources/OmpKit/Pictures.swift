import Foundation
import OmpRpc

/// Pictures of a conversation, as small as they show: the computer makes them so (`docs/remote-protocol.md`, Pictures).
extension Remote {
	public var showsPictures: Bool { features.contains("pictures") }

	/// The pictures of an entry, `count` of them in their order, as files on this device, the longer side of each at most
	/// `most` pixels; none where the computer has one no more. An entry never changes: what came once is not asked again.
	public func pictures(of entry: String, in session: Session, count: Int, most: Int) async throws -> [URL?] {
		let cache = fileCache
		let names = (0..<count).map { "\(session.sessionId ?? "")/\(entry)/\($0)-\(most).webp" }
		if let kept = await cache.pictures(names) { return kept }
		#if DEBUG
			if let demo = demoPictures?(entry) { return await cache.keep(demo, as: names) }
		#endif
		let whole = try await session.run(Wire.Command.GetEntry(entryId: entry, pictures: most)).entry
		let blocks = whole["message"]?.member("content")?.items ?? []
		return await cache.keep(blocks.filter { $0.member("type")?.text == "image" }.map { $0.member("data")?.text.flatMap { Data(base64Encoded: $0) } }, as: names)
	}

	/// The picture in a file of the computer as it is now, as a file on this device.
	public func picture(at path: String, most: Int) async throws -> URL? {
		struct Picture: Decodable { var data: Data }
		#if DEBUG
			if let demo = demoPictures?(path)?.first { return await fileCache.keep([demo], as: ["\(path)/\(most).webp"]).first ?? nil }
		#endif
		return await fileCache.keep([try await ask(.picture(path, most: most), for: Picture.self).data], as: ["\(path)/\(most).webp"]).first ?? nil
	}
}

extension JSONValue {
	fileprivate func member(_ name: String) -> JSONValue? { if case .object(let members) = self { members[name] } else { nil } }
	fileprivate var items: [JSONValue]? { if case .array(let items) = self { items } else { nil } }
	fileprivate var text: String? { if case .string(let text) = self { text } else { nil } }
}

extension FileCache {
	/// What is kept under these names, all of it or none.
	@concurrent func pictures(_ names: [String]) async -> [URL]? { names.allSatisfy { facts(of: $0) != nil } ? names.map(url(of:)) : nil }

	@concurrent func keep(_ pictures: [Data?], as names: [String]) async -> [URL?] {
		zip(pictures, names).map { data, name in
			guard let data, let part = try? part() else { return nil }
			defer { try? part.handle.close() }
			guard (try? part.handle.write(contentsOf: data)) != nil else { return nil }
			return try? publish(part.url, facts: FileFacts(size: Int64(data.count), mtime: 0), of: name)
		}
	}
}
