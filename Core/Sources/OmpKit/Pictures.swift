import Foundation

/// Pictures of a conversation, as small as they show: the computer makes them so (`docs/remote-protocol.md`, Pictures).
extension Remote {
	public var showsPictures: Bool { features.contains("pictures") }

	/// The `index`th picture of an entry, as a file on this device, its longer side at most `most` pixels. An entry never
	/// changes: what came once is not asked for again while it is kept.
	public func picture(_ index: Int, of entry: String, in session: Session, most: Int) async throws -> URL? {
		let name = "\(session.sessionId ?? "")/\(entry)/\(index)-\(most).webp"
		let cache = fileCache.pictures
		if let kept = await cache.picture(name) { return kept }
		#if DEBUG
			if let demo = demoPictures?(entry) { return demo.indices.contains(index) ? await cache.keep(demo[index], as: name) : nil }
		#endif
		return await cache.keep(try await Self.bytes(.picture(index, of: entry, in: session.pid, most: most), from: connection), as: name)
	}

	/// The picture in a file of the computer as it is now.
	public func picture(at path: String, most: Int) async throws -> URL? {
		let (cache, name) = (fileCache.pictures, "\(path)/\(most).webp")
		#if DEBUG
			if let demo = demoPictures?(path)?.first { return await cache.keep(demo, as: name) }
		#endif
		return await cache.keep(try await Self.bytes(.picture(path, most: most), from: connection), as: name)
	}

	/// A picture as it comes, in pieces at the pace of the line; given up with the task that asks.
	@concurrent private nonisolated static func bytes(_ request: HubRequest, from connection: Connection) async throws -> Data {
		let (fetch, frames) = (FileFetch(), await connection.pieces(request))
		var data = Data()
		for try await frame in frames {
			switch fetch.take(frame: frame) {
			case .bytes(let bytes, _, _, let whole):
				data += bytes
				if whole != nil { return data }
			case .failed(let why): throw LinkError.refused(why)
			case .nothing: continue
			case .same, .folder, .changed: throw LinkError.protocolMismatch
			}
		}
		throw CancellationError()
	}
}

extension FileCache {
	/// Previews and pictures shown large, apart from the files: those looked at longest ago go once there are many.
	var pictures: FileCache { FileCache(folder: folder.appending(path: "pictures", directoryHint: .isDirectory)) }

	/// The most the pictures of a computer take on this device.
	static let picturesBytes = 200 << 20

	@concurrent func picture(_ name: String) async -> URL? {
		guard facts(of: name) != nil else { return nil }
		let file = url(of: name)
		// What is looked at now goes last. Its own time is that of its bytes, which tells a copy changed here.
		try? FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: meta(of: file).path)
		return file
	}

	@concurrent func keep(_ data: Data, as name: String) async -> URL? {
		guard let part = try? part() else { return nil }
		do {
			try part.handle.write(contentsOf: data)
			try part.handle.close()
			let file = try publish(part.url, facts: FileFacts(size: Int64(data.count), mtime: 0), of: name)
			trim(to: Self.picturesBytes)
			return file
		} catch {
			try? part.handle.close()
			try? FileManager.default.removeItem(at: part.url)
			return nil
		}
	}

	/// Lets go of what was looked at longest ago, until the rest takes at most `bytes`.
	func trim(to bytes: Int) {
		let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
		let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
		func facts(_ file: URL) -> (size: Int, time: Date) {
			let values = try? file.resourceValues(forKeys: keys)
			return (values?.fileSize ?? 0, values?.contentModificationDate ?? .distantPast)
		}
		let metas = files.filter { $0.pathExtension == "json" }.map { (meta: $0, file: $0.deletingPathExtension(), time: facts($0).time) }
		var taken = metas.reduce(0) { $0 + facts($1.file).size }
		guard taken > bytes else { return }
		for old in metas.sorted(by: { $0.time < $1.time }) where taken > bytes {
			taken -= facts(old.file).size
			try? FileManager.default.removeItem(at: old.meta)
			try? FileManager.default.removeItem(at: old.file)
		}
	}
}
