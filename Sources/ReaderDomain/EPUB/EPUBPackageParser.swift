import Foundation

public enum EPUBPackageParser {
    public static func parse(
        archiveURL: URL,
        destination: URL,
        limits: EPUBLimits = EPUBLimits(),
        observe: EPUBPreparationObserver? = nil
    ) throws -> EPUBPackage {
        try Task.checkCancellation()
        guard limits.spineItems > 0 else {
            throw EPUBError.limitExceeded
        }

        let trace = EPUBPreparationTrace(observer: observe)
        trace.emit(.archive)
        let extraction = try EPUBArchive.extract(archiveURL: archiveURL, to: destination, limits: limits)
        do {
            trace.emit(.package)
            for path in extraction.entries.keys {
                let lower = path.lowercased()
                if lower == "meta-inf/rights.xml" {
                    throw EPUBError.unsupportedContent
                }
            }

            guard let mimetypeEntry = extraction.entries["mimetype"] else {
                throw EPUBError.invalidArchive
            }
            guard mimetypeEntry.byteCount <= limits.xmlBytes else { throw EPUBError.limitExceeded }
            let mimeData = try readExtractedFile(at: "mimetype", under: destination, expectedSize: mimetypeEntry.byteCount)
            guard String(data: mimeData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    == "application/epub+zip" else { throw EPUBError.invalidArchive }

            guard let containerEntry = extraction.entries.values.first(where: { $0.path.lowercased() == "meta-inf/container.xml" }) else {
                throw EPUBError.invalidPackage
            }
            guard containerEntry.byteCount <= limits.xmlBytes else {
                throw EPUBError.limitExceeded
            }
            let containerData = try readExtractedFile(
                at: containerEntry.path,
                under: destination,
                expectedSize: containerEntry.byteCount
            )
            let opfPath = try parseContainer(containerData, limits: limits)

            guard let opfEntry = extraction.entries[opfPath] else {
                throw EPUBError.invalidPackage
            }
            guard opfEntry.byteCount <= limits.xmlBytes else {
                throw EPUBError.limitExceeded
            }
            let opfData = try readExtractedFile(at: opfPath, under: destination, expectedSize: opfEntry.byteCount)
            let opf = try parseOPF(opfData, opfPath: opfPath, limits: limits)

            let title = opf.title.isEmpty ? "未命名书籍" : opf.title
            guard !opf.spineIDRefs.isEmpty else {
                throw EPUBError.invalidPackage
            }
            guard opf.spineIDRefs.count <= limits.spineItems else {
                throw EPUBError.limitExceeded
            }

            var manifestByID: [String: ManifestItem] = [:]
            var manifestByPath: [String: ManifestItem] = [:]
            var manifestMediaTypesByPath: [String: String] = [:]
            for item in opf.manifestItems {
                manifestByID[item.id] = item
                manifestByPath[item.path] = item
                manifestMediaTypesByPath[item.path] = item.mediaType
            }

            var spinePaths: [String] = []
            spinePaths.reserveCapacity(opf.spineIDRefs.count)
            var spineSet: Set<String> = []
            for idref in opf.spineIDRefs {
                guard let item = manifestByID[idref] else {
                    throw EPUBError.invalidPackage
                }
                if item.properties.contains("mathml") ||
                    item.properties.contains("scripted") ||
                    item.properties.contains("remote-resources") ||
                    item.properties.contains("rendition:layout-pre-paginated") ||
                    item.properties.contains("layout-pre-paginated") {
                    throw EPUBError.unsupportedContent
                }
                guard item.isHTMLDocument else {
                    throw EPUBError.unsupportedContent
                }
                guard extraction.entries[item.path] != nil else {
                    throw EPUBError.invalidPackage
                }
                guard spineSet.insert(item.path).inserted else {
                    throw EPUBError.invalidPackage
                }
                spinePaths.append(item.path)
            }

            // Optional navigation must not invalidate already verified spine content.
            let navCandidates = opf.manifestItems.filter { $0.properties.contains("nav") }
            let navItem = navCandidates.count == 1 ? navCandidates.first : nil
            var rawNavData: Data?
            if let navItem, navItem.isHTMLDocument,
               let entry = extraction.entries[navItem.path],
               entry.byteCount <= min(limits.xmlBytes, limits.xhtmlBytes) {
                rawNavData = try readExtractedFile(at: navItem.path, under: destination, expectedSize: entry.byteCount)
            }

            var linksByPath: [String: [EPUBResolvedLink]] = [:]
            var chapterResources: [String: EPUBResource] = [:]
            var fragmentIDsByPath: [String: Set<String>] = [:]
            var textNodesByPath: [String: [String]] = [:]
            var referencedBodyImages: Set<String> = []
            var validatedImageMediaTypes: [String: String] = [:]
            var validatedFontMediaTypes: [String: String] = [:]
            var fontAlgorithms: [String: EPUBFontObfuscation.Algorithm] = [:]
            for path in extraction.entries.keys where path.lowercased() == "meta-inf/encryption.xml" {
                guard let entry = extraction.entries[path], entry.byteCount <= limits.xmlBytes else {
                    throw EPUBError.limitExceeded
                }
                let data = try readExtractedFile(at: path, under: destination, expectedSize: entry.byteCount)
                let declarations = try EPUBFontObfuscation.declarations(data: data,
                    manifest: manifestMediaTypesByPath, entries: Set(extraction.entries.keys), limit: limits.xmlBytes)
                for (font, algorithm) in declarations {
                    guard fontAlgorithms[font] == nil else { throw EPUBError.unsupportedContent }
                    fontAlgorithms[font] = algorithm
                }
            }
            let styleCache = EPUBAuthorStyles.ValidationCache()
            let idpfKey = fontAlgorithms.values.contains(.idpf)
                ? try EPUBFontObfuscation.idpfKey(opfData: opfData, limit: limits.xmlBytes) : nil
            let adobeKey = fontAlgorithms.values.contains(.adobe)
                ? try EPUBFontObfuscation.adobeKey(opfData: opfData, limit: limits.xmlBytes) : nil
            let fontPreparation = EPUBFontPreparation(entries: extraction.entries, algorithms: fontAlgorithms,
                idpfKey: idpfKey, adobeKey: adobeKey)
            styleCache.fontPreparation = fontPreparation
            let extractedEntrySizes = extraction.entries.mapValues(\.byteCount)
            var aggregatedStyleIssues: Set<EPUBStyleIssue> = []
            var aggregatedFontDiagnostics: [EPUBFontDiagnostic] = []
            var aggregatedUsesReaderLayout = false
            var retainedSanitizedBytes = 0
            trace.totalChapters = spinePaths.count
            trace.emit(.chapters)

            for spinePath in spinePaths {
                try autoreleasepool {
                try Task.checkCancellation()
                guard let spineEntry = extraction.entries[spinePath] else {
                    throw EPUBError.invalidPackage
                }
                guard spineEntry.byteCount <= limits.xhtmlBytes else {
                    throw EPUBError.limitExceeded
                }
                let rawXHTML = try readExtractedFile(at: spinePath, under: destination, expectedSize: spineEntry.byteCount)
                let sanitized = try EPUBContentPolicy.sanitizeXHTML(
                    data: rawXHTML,
                    path: spinePath,
                    manifestByPath: manifestMediaTypesByPath,
                    spineSet: spineSet,
                    destination: destination,
                    limits: limits,
                    styleCache: styleCache,
                    extractedEntries: extractedEntrySizes
                )
                // Shared styles are expanded per chapter. Enforce the existing output
                // budget before retaining the next result, not after collecting the book.
                guard sanitized.xhtmlData.count <= limits.expandedBytes - retainedSanitizedBytes else {
                    throw EPUBError.limitExceeded
                }
                retainedSanitizedBytes += sanitized.xhtmlData.count
                aggregatedStyleIssues.formUnion(sanitized.styleCompatibility.issues)
                aggregatedFontDiagnostics = EPUBFontDiagnostic.bounded(aggregatedFontDiagnostics + sanitized.styleCompatibility.fontDiagnostics)
                if sanitized.styleCompatibility.usesReaderLayout {
                    aggregatedUsesReaderLayout = true
                }
                // Retain only current XHTML in this unpublished work directory.
                try writeSanitizedFile(sanitized.xhtmlData, at: spinePath, under: destination)
                chapterResources[spinePath] = EPUBResource(path: spinePath, mediaType: "application/xhtml+xml",
                    sha256: EPUBResourceStore.digest(sanitized.xhtmlData), byteCount: sanitized.xhtmlData.count)
                linksByPath[spinePath] = sanitized.referencedLinks
                fragmentIDsByPath[spinePath] = sanitized.fragmentIDs
                textNodesByPath[spinePath] = sanitized.textNodes
                referencedBodyImages.formUnion(sanitized.referencedImages)
                for (path, mediaType) in sanitized.imageMediaTypes {
                    if let previous = validatedImageMediaTypes[path], previous != mediaType {
                        throw EPUBError.corruptResource
                    }
                    validatedImageMediaTypes[path] = mediaType
                }
                for (path, mediaType) in sanitized.referencedFonts {
                    if let previous = validatedFontMediaTypes[path], previous != mediaType {
                        throw EPUBError.corruptResource
                    }
                    validatedFontMediaTypes[path] = mediaType
                }
                trace.completedChapters += 1
                trace.outputBytes = retainedSanitizedBytes
                trace.peakChapterBytes = max(trace.peakChapterBytes, sanitized.xhtmlData.count)
                trace.resourcePresenceChecks = styleCache.presenceCheckCount
                trace.resourcePresenceHits = styleCache.presenceCacheHits
                if trace.completedChapters % 64 == 0 || trace.completedChapters == spinePaths.count {
                    trace.emit(.chapters)
                }
                }
            }

            trace.emit(.navigation)
            // Remove exact href attributes emitted by our serializer, never original markup.
            for spinePath in spinePaths {
                try Task.checkCancellation()
                let broken = (linksByPath[spinePath] ?? []).filter { link in
                    !spineSet.contains(link.path) ||
                        (link.fragment.map { fragmentIDsByPath[link.path]?.contains($0) != true } ?? false)
                }
                guard !broken.isEmpty, let resource = chapterResources[spinePath] else { continue }
                let data = try readExtractedFile(at: spinePath, under: destination, expectedSize: resource.byteCount)
                guard EPUBResourceStore.digest(data) == resource.sha256,
                      var markup = String(data: data, encoding: .utf8) else { throw EPUBError.corruptResource }
                for link in broken {
                    let href = link.path == spinePath && link.fragment != nil
                        ? "#" + (link.fragment ?? "")
                        : EPUBResourcePath.relativeHref(from: spinePath, to: link.path, fragment: link.fragment)
                    markup = markup.replacingOccurrences(of: " href=\"\(EPUBContentPolicy.escapeXMLAttribute(href))\"", with: "")
                }
                let clean = Data(markup.utf8)
                try writeSanitizedFile(clean, at: spinePath, under: destination)
                chapterResources[spinePath] = EPUBResource(path: spinePath, mediaType: resource.mediaType,
                    sha256: EPUBResourceStore.digest(clean), byteCount: clean.count)
                aggregatedStyleIssues.insert(.navigationUnavailable)
            }
            linksByPath.removeAll()

            func optionalNavigation(_ body: () throws -> [EPUBNavigationItem]) throws -> [EPUBNavigationItem]? {
                do { return try body() }
                catch EPUBError.invalidPackage { return nil }
                catch EPUBError.limitExceeded { return nil }
            }
            var parsedNavigation: [EPUBNavigationItem]?
            if let navItem, let rawNavData,
               let xml = try EPUBXMLSupport.prepareDecodableXMLData(rawNavData, limit: min(limits.xmlBytes, limits.xhtmlBytes)) {
                parsedNavigation = try optionalNavigation {
                    try EPUBNavigationParser.parsePreparedNavigationDocument(xml, navPath: navItem.path,
                        spineSet: spineSet, fragmentIDsByPath: fragmentIDsByPath)
                }
            }
            // Valid EPUB3 nav wins; an obsolete NCX is neither read nor required.
            if parsedNavigation?.isEmpty != false,
               let ncxItem = (opf.spineTOCID.flatMap { manifestByID[$0] })
                    ?? opf.manifestItems.first(where: { $0.mediaType == "application/x-dtbncx+xml" }),
               ncxItem.mediaType == "application/x-dtbncx+xml",
               let entry = extraction.entries[ncxItem.path], entry.byteCount <= limits.xmlBytes {
                let data = try readExtractedFile(at: ncxItem.path, under: destination, expectedSize: entry.byteCount)
                if let xml = try EPUBXMLSupport.prepareDecodableXMLData(data, limit: limits.xmlBytes) {
                    parsedNavigation = try optionalNavigation {
                        try EPUBNavigationParser.parsePreparedNCX(xml, ncxPath: ncxItem.path,
                            spineSet: spineSet, fragmentIDsByPath: fragmentIDsByPath)
                    }
                }
            }
            let navigation: [EPUBNavigationItem]
            if let parsedNavigation, !parsedNavigation.isEmpty {
                navigation = parsedNavigation
            } else {
                aggregatedStyleIssues.insert(.navigationUnavailable)
                navigation = spinePaths.enumerated().map { index, path in
                    EPUBNavigationItem(title: "Chapter \(index + 1)", path: path, fragment: nil, depth: 0)
                }
            }

            let coverCandidate: ManifestItem?
            if let propCover = opf.manifestItems.first(where: { $0.properties.contains("cover-image") }) {
                coverCandidate = propCover
            } else if let metaCoverID = opf.metaCoverID {
                coverCandidate = manifestByID[metaCoverID]
            } else {
                coverCandidate = nil
            }

            let resolvedCoverPath: String?
            if let candidate = coverCandidate,
               ["image/jpeg", "image/png", "image/webp"].contains(candidate.mediaType),
               let coverEntry = extraction.entries[candidate.path] {
                guard coverEntry.byteCount <= limits.imageBytes else {
                    throw EPUBError.limitExceeded
                }
                if candidate.mediaType == "image/webp", !referencedBodyImages.contains(candidate.path) {
                    // Optional covers retain their fallback behavior, but never publish
                    // animated or malformed WebP as a validated static resource.
                    do {
                        let handle = try FileHandle(forReadingFrom: fileURL(for: candidate.path, under: destination))
                        defer { try? handle.close() }
                        let data = try handle.read(upToCount: limits.imageBytes + 1) ?? Data()
                        guard data.count == coverEntry.byteCount else { throw EPUBError.corruptResource }
                        try EPUBContentPolicy.verifyImageData(data, mediaType: candidate.mediaType)
                        resolvedCoverPath = candidate.path
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        resolvedCoverPath = nil
                    }
                } else {
                    resolvedCoverPath = candidate.path
                }
            } else {
                resolvedCoverPath = nil
            }

            trace.emit(.resources)
            var servedResources: [EPUBResource] = []
            var servedPaths: Set<String> = []
            var totalServedBytes = 0

            for spinePath in spinePaths {
                try Task.checkCancellation()
                guard let resource = chapterResources[spinePath] else { throw EPUBError.invalidPackage }
                guard resource.byteCount <= limits.expandedBytes - totalServedBytes else { throw EPUBError.limitExceeded }
                totalServedBytes += resource.byteCount
                servedResources.append(resource)
                servedPaths.insert(spinePath)
            }

            var imagePaths = referencedBodyImages
            if let resolvedCoverPath {
                imagePaths.insert(resolvedCoverPath)
            }
            for imagePath in imagePaths.sorted() {
                guard let mediaType = validatedImageMediaTypes[imagePath] ?? manifestByPath[imagePath]?.mediaType,
                      ["image/jpeg", "image/png", "image/webp"].contains(mediaType),
                      let imgEntry = extraction.entries[imagePath] else {
                    throw EPUBError.invalidPackage
                }
                guard imgEntry.byteCount <= limits.imageBytes,
                      imgEntry.byteCount <= limits.expandedBytes - totalServedBytes else {
                    throw EPUBError.limitExceeded
                }
                totalServedBytes += imgEntry.byteCount
                servedResources.append(
                    EPUBResource(
                        path: imagePath,
                        mediaType: mediaType,
                        sha256: imgEntry.sha256,
                        byteCount: imgEntry.byteCount
                    )
                )
                servedPaths.insert(imagePath)
            }

            var totalFontBytes = 0
            for fontPath in validatedFontMediaTypes.keys.sorted() {
                guard let fontMediaType = validatedFontMediaTypes[fontPath],
                      EPUBAuthorStyles.allowedFontMediaTypes.contains(fontMediaType),
                      let item = manifestByPath[fontPath],
                      EPUBAuthorStyles.isSupportedFontManifestMediaType(item.mediaType),
                      let fontEntry = extraction.entries[fontPath] else {
                    throw EPUBError.invalidPackage
                }
                let fontResource = fontPreparation.resources[fontPath] ?? EPUBResource(path: fontPath,
                    mediaType: fontMediaType, sha256: fontEntry.sha256, byteCount: fontEntry.byteCount)
                guard fontResource.byteCount > 0,
                      fontResource.byteCount <= EPUBAuthorStyles.maxFontBytes,
                      fontResource.byteCount <= EPUBAuthorStyles.maxTotalFontBytes - totalFontBytes,
                      fontResource.byteCount <= limits.expandedBytes - totalServedBytes else {
                    throw EPUBError.limitExceeded
                }
                totalFontBytes += fontResource.byteCount
                totalServedBytes += fontResource.byteCount
                servedResources.append(fontResource)
                servedPaths.insert(fontPath)
            }
            for extractedPath in extraction.entries.keys where !servedPaths.contains(extractedPath) {
                let url = fileURL(for: extractedPath, under: destination)
                try? FileManager.default.removeItem(at: url)
            }

            let styleCompatibility = EPUBStyleCompatibility(
                issues: Array(aggregatedStyleIssues),
                usesReaderLayout: aggregatedUsesReaderLayout,
                fontDiagnostics: aggregatedFontDiagnostics
            )

            trace.emit(.complete)
            return EPUBPackage(
                sourceSHA256: extraction.sourceSHA256,
                parserVersion: EPUBFormat.parserVersion,
                title: title,
                spine: spinePaths,
                navigation: navigation,
                resources: servedResources,
                textNodes: textNodesByPath,
                coverPath: resolvedCoverPath,
                styleCompatibility: styleCompatibility,
                woff2Revision: styleCompatibility.mayContainEmbeddedWOFF2 || fontPreparation.formats.values.contains(.woff2)
                    ? .boundedSFNT : nil
            )
        } catch {
            trace.emit(trace.stage, failure: error)
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private struct ManifestItem {
        let id: String
        let path: String
        let mediaType: String
        let properties: Set<String>
        var isHTMLDocument: Bool { mediaType == "application/xhtml+xml" || mediaType == "text/html" }
    }

    private struct ParsedOPF {
        let title: String
        let manifestItems: [ManifestItem]
        let spineIDRefs: [String]
        let spineTOCID: String?
        let metaCoverID: String?
    }

    private static func fileURL(for canonicalPath: String, under destination: URL) -> URL {
        var url = destination
        for component in canonicalPath.split(separator: "/") {
            url.appendPathComponent(String(component))
        }
        return url
    }

    private static func readExtractedFile(at canonicalPath: String, under destination: URL, expectedSize: Int) throws -> Data {
        let url = fileURL(for: canonicalPath, under: destination)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        if values.isSymbolicLink == true {
            throw EPUBError.unsafePath
        }
        guard values.isRegularFile == true, values.fileSize == expectedSize else {
            throw EPUBError.corruptResource
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: expectedSize + 1) ?? Data()
        guard data.count == expectedSize else {
            throw EPUBError.corruptResource
        }
        return data
    }

    private static func writeSanitizedFile(_ data: Data, at canonicalPath: String, under destination: URL) throws {
        let url = fileURL(for: canonicalPath, under: destination)
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        if values.isSymbolicLink == true {
            throw EPUBError.unsafePath
        }
        guard values.isRegularFile == true else {
            throw EPUBError.corruptResource
        }
        try data.write(to: url, options: .atomic)
    }

    private static func parseContainer(_ rawData: Data, limits: EPUBLimits) throws -> String {
        let xmlData = try EPUBXMLSupport.prepareXMLData(rawData, limit: limits.xmlBytes)
        let delegate = ContainerXMLDelegate()
        try EPUBXMLSupport.parse(xmlData, delegate: delegate)
        guard delegate.sawContainer, delegate.sawRootfiles, let rawFullPath = delegate.selectedFullPath else {
            throw EPUBError.invalidPackage
        }
        let resolved: (path: String, fragment: String?)
        do {
            resolved = try EPUBResourcePath.resolveBookReference(rawFullPath, relativeTo: "")
        } catch let error as EPUBError {
            throw error
        } catch {
            throw EPUBError.invalidPackage
        }
        guard resolved.fragment == nil else {
            throw EPUBError.invalidPackage
        }
        return resolved.path
    }

    private static func parseOPF(_ rawData: Data, opfPath: String, limits: EPUBLimits) throws -> ParsedOPF {
        let xmlData = try EPUBXMLSupport.prepareXMLData(rawData, limit: limits.xmlBytes)
        let delegate = OPFPackageDelegate(opfPath: opfPath, limits: limits)
        try EPUBXMLSupport.parse(xmlData, delegate: delegate)
        guard delegate.sawPackage, delegate.sawMetadata, delegate.sawManifest, delegate.sawSpine else {
            throw EPUBError.invalidPackage
        }
        return ParsedOPF(
            title: delegate.title,
            manifestItems: delegate.manifestItems,
            spineIDRefs: delegate.spineIDRefs,
            spineTOCID: delegate.spineTOCID,
            metaCoverID: delegate.metaCoverID
        )
    }

    private final class ContainerXMLDelegate: EPUBXMLBaseDelegate {
        var sawContainer = false
        var sawRootfiles = false
        var selectedFullPath: String?

        override func handleStartElement(
            name: String,
            localName: String,
            prefix: String?,
            attributes: [String: String],
            parser: XMLParser
        ) throws {
            let lower = localName.lowercased()
            if lower == "container" {
                sawContainer = true
            } else if lower == "rootfiles" {
                guard sawContainer else { throw EPUBError.invalidPackage }
                sawRootfiles = true
            } else if lower == "rootfile" {
                guard sawRootfiles else { throw EPUBError.invalidPackage }
                guard let fullPath = attributes["full-path"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !fullPath.isEmpty else {
                    throw EPUBError.invalidPackage
                }
                if let mediaType = attributes["media-type"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !mediaType.isEmpty,
                   mediaType.lowercased() != "application/oebps-package+xml" {
                    throw EPUBError.invalidPackage
                }
                if selectedFullPath == nil {
                    selectedFullPath = fullPath
                }
            }
        }
    }

    private final class OPFPackageDelegate: EPUBXMLBaseDelegate {
        let opfPath: String
        let limits: EPUBLimits

        var sawPackage = false
        var sawMetadata = false
        var sawManifest = false
        var sawSpine = false

        var inMetadata = false
        var inManifest = false
        var inSpine = false
        var inTitle = false
        var currentTitle = ""
        var title = ""

        var activeMetaProperty: String?
        var currentMetaText = ""
        var metaCoverID: String?

        var manifestItems: [ManifestItem] = []
        var seenManifestIDs: Set<String> = []
        var seenManifestPaths: Set<String> = []

        var spineIDRefs: [String] = []
        var spineTOCID: String?

        init(opfPath: String, limits: EPUBLimits) {
            self.opfPath = opfPath
            self.limits = limits
        }

        override func handleStartElement(
            name: String,
            localName: String,
            prefix: String?,
            attributes: [String: String],
            parser: XMLParser
        ) throws {
            let lower = localName.lowercased()
            if lower == "package" {
                guard !sawPackage, ["2.0", "3.0"].contains(attributes["version"] ?? "") else { throw EPUBError.invalidPackage }
                sawPackage = true
                return
            }
            guard sawPackage else { throw EPUBError.invalidPackage }

            if lower == "metadata" {
                guard !sawMetadata else { throw EPUBError.invalidPackage }
                sawMetadata = true
                inMetadata = true
                return
            }
            if lower == "manifest" {
                guard !sawManifest else { throw EPUBError.invalidPackage }
                sawManifest = true
                inManifest = true
                return
            }
            if lower == "spine" {
                guard !sawSpine else { throw EPUBError.invalidPackage }
                sawSpine = true
                inSpine = true
                if let toc = attributes["toc"]?.trimmingCharacters(in: .whitespacesAndNewlines), !toc.isEmpty {
                    spineTOCID = toc
                }
                return
            }

            if inMetadata {
                if lower == "title" {
                    inTitle = true
                    currentTitle = ""
                } else if lower == "meta" {
                    let metaName = attributes["name"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let metaContent = attributes["content"]?.trimmingCharacters(in: .whitespacesAndNewlines)
                    if metaName == "fixed-layout", metaContent?.lowercased() == "true" {
                        throw EPUBError.unsupportedContent
                    }
                    if metaName == "rendition:layout", metaContent?.lowercased() == "pre-paginated" {
                        throw EPUBError.unsupportedContent
                    }
                    if metaName == "cover", let metaContent, !metaContent.isEmpty, metaCoverID == nil {
                        metaCoverID = metaContent
                    }
                    if let prop = attributes["property"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
                        activeMetaProperty = prop
                        currentMetaText = ""
                    }
                }
                return
            }

            if inManifest, lower == "item" {
                guard let id = attributes["id"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let rawHref = attributes["href"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      let mediaType = attributes["media-type"]?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                      !id.isEmpty, !rawHref.isEmpty, !mediaType.isEmpty else {
                    throw EPUBError.invalidPackage
                }
                guard seenManifestIDs.insert(id).inserted else {
                    throw EPUBError.invalidPackage
                }
                let resolved = try EPUBResourcePath.resolveBookReference(rawHref, relativeTo: opfPath)
                guard resolved.fragment == nil else {
                    throw EPUBError.invalidPackage
                }
                guard seenManifestPaths.insert(resolved.path).inserted else {
                    throw EPUBError.invalidPackage
                }
                let propTokens = Set(
                    (attributes["properties"] ?? "")
                        .lowercased()
                        .split(whereSeparator: { $0.isWhitespace })
                        .map(String.init)
                )
                manifestItems.append(
                    ManifestItem(
                        id: id,
                        path: resolved.path,
                        mediaType: mediaType == "image/jpg" ? "image/jpeg" : mediaType,
                        properties: propTokens
                    )
                )
                return
            }

            if inSpine, lower == "itemref" {
                let propTokens = Set(
                    (attributes["properties"] ?? "")
                        .lowercased()
                        .split(whereSeparator: { $0.isWhitespace })
                        .map(String.init)
                )
                if propTokens.contains("rendition:layout-pre-paginated") || propTokens.contains("layout-pre-paginated") {
                    throw EPUBError.unsupportedContent
                }
                guard let idref = attributes["idref"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !idref.isEmpty else {
                    throw EPUBError.invalidPackage
                }
                spineIDRefs.append(idref)
                guard spineIDRefs.count <= limits.spineItems else {
                    throw EPUBError.limitExceeded
                }
            }
        }

        override func handleEndElement(
            name: String,
            localName: String,
            prefix: String?,
            parser: XMLParser
        ) throws {
            let lower = localName.lowercased()
            if lower == "metadata" {
                inMetadata = false
            } else if lower == "manifest" {
                inManifest = false
            } else if lower == "spine" {
                inSpine = false
            } else if inMetadata, lower == "title", inTitle {
                inTitle = false
                let trimmed = currentTitle
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                if title.isEmpty, !trimmed.isEmpty {
                    title = trimmed
                }
                currentTitle = ""
            } else if inMetadata, lower == "meta", let prop = activeMetaProperty {
                let value = currentMetaText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                activeMetaProperty = nil
                currentMetaText = ""
                if (prop == "rendition:layout" || prop.hasSuffix(":layout")), value == "pre-paginated" {
                    throw EPUBError.unsupportedContent
                }
            }
        }

        override func handleCharacters(_ string: String, parser: XMLParser) throws {
            if inTitle {
                currentTitle.append(string)
            } else if activeMetaProperty != nil {
                currentMetaText.append(string)
            }
        }
    }
}
