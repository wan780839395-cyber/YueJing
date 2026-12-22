import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import ReaderDomain

struct StoryPortraitTests {
    typealias Store = StoryCharacterVisualStore
    typealias Sheet = StoryCharacterVisualSheet
    typealias Generator = StoryImageGenerator

    private actor Wire {
        let reply: Data
        var submissions: [Data] = []
        var requests: [URLRequest] = []
        var downloads = 0
        init(image: Data) throws {
            reply = try JSONSerialization.data(withJSONObject: ["data": [["b64_json": image.base64EncodedString()]]])
        }
        func send(_ request: URLRequest, reject: Int? = nil) throws -> Data {
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            submissions.append(try #require(request.httpBody))
            requests.append(request)
            if let reject { throw StoryModelTransportError.http(reject) }
            return reply
        }

        func brokenDownload(_ request: URLRequest) throws -> Data {
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            if request.httpMethod == "POST" {
                submissions.append(try #require(request.httpBody))
                return Data(#"{"data":[{"url":"https://cdn.invalid/result.png"}]}"#.utf8)
            }
            #expect(request.httpMethod == "GET" && request.url?.host == "cdn.invalid")
            downloads += 1
            throw StoryModelTransportError.http(422)
        }
    }

    private struct Fixture {
        let suite = UUID().uuidString
        let id = UUID()
        let defaults: UserDefaults
        let dir: URL
        let old: URL
        let photo: Data
        let wire: Wire
        let config = StoryImageModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/images/generations")!, model: "synthetic")

        init() throws {
            let name = suite
            defaults = try #require(UserDefaults(suiteName: name))
            dir = try EPUBTestSupport.makeWorkspace(prefix: "YueJing-Portraits-")
            old = dir.appendingPathComponent("previous.png")
            try EPUBTestSupport.pngData(width: 7, height: 9).write(to: old)
            photo = try EPUBTestSupport.pngData(width: 9, height: 12)
            wire = try Wire(image: photo)
        }

        func remove() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }

        func person(_ name: String = "青禾") -> Sheet {
            var person = Sheet(name: name, outfitTokens: "红衣", roleTag: "信使")
            person.dossier.gender = "女"
            person.dossier.species = "人族"
            person.dossier.age = "二十二岁"
            person.dossier.face = "左颊梨涡"
            person.dossier.hairColor = "乌发"
            person.dossier.privateNotes = "非公开背景"
            return person
        }

        func stored(_ character: UUID) throws -> Sheet {
            try #require(Store.load(sessionID: id, defaults: defaults).first { $0.id == character })
        }

        func queue(_ person: Sheet) throws -> Sheet {
            Store.upsert(person, sessionID: id, defaults: defaults)
            try Store.prepareFirstPortraits(sessionID: id, changedIDs: [person.id], turn: 1, defaults: defaults)
            return try stored(person.id)
        }

        func pending(profile: StoryCharacterProfile? = nil) -> [Sheet] {
            Store.portraitCandidates(sessionID: id, profile: profile, stylePreset: nil, defaults: defaults)
        }

        func generate(_ person: Sheet, method: StoryPortraitMethod = .redesign, styling: String = "",
                      automatic: Bool = false, candidate: Bool = false, turn: Int = 1,
                      before: (@Sendable () async -> Void)? = nil, reject: Int? = nil,
                      allowSizeFallback: Bool = false) async throws -> Sheet {
            let wire = wire
            let result = try await Generator.generateCharacterPortrait(
                for: person, stylePrompt: "庭院", configuration: config, sessionID: id,
                effectiveTurnIndex: turn, directory: dir, defaults: defaults,
                profile: .init(gender: "男", age: "五十岁", identity: "主角专属身份"),
                automatic: automatic, method: method, styling: styling,
                asCandidate: candidate, allowSizeFallback: allowSizeFallback, onSubmission: before,
                fetch: { request in try await wire.send(request, reject: reject) }
            )
            return result.updatedSheet
        }

        func apply(_ action: StoryPortraitAction, _ sheet: Sheet, turn: Int) throws -> Sheet {
            try Store.applyPortrait(action, to: sheet, sessionID: id, turn: turn, defaults: defaults)
        }
    }

    @Test func legacyOffIsPreservedAndLateDossierOnlyQueuesAnIntroducedPerson() throws {
        let f = try Fixture()
        defer { f.remove() }
        let settings = StoryImageRuntimeSettings.self
        f.defaults.set(false, forKey: settings.autoGenerateKey)
        settings.setAutoGenerateEnabled(true, defaults: f.defaults)
        #expect(!settings.autoPortraitEnabled(defaults: f.defaults))
        let legacy = (0..<300).map { f.person("旧人物\($0)") }
        Store.save(legacy, sessionID: f.id, defaults: f.defaults)
        var fresh = Sheet(name: "青禾", roleTag: "配角")
        fresh = try f.queue(fresh)
        #expect(fresh.portrait.firstRequest == nil)
        settings.setAutoPortraitEnabled(true, defaults: f.defaults)
        settings.setAutoGenerateEnabled(false, defaults: f.defaults)
        #expect(!settings.autoGenerateEnabled(defaults: f.defaults))
        #expect(settings.autoPortraitEnabled(defaults: f.defaults))
        #expect(f.pending().isEmpty)
        settings.setPureTavern(true, sessionID: f.id)
        defer { settings.setPureTavern(false, sessionID: f.id) }
        fresh = try f.queue(fresh)
        #expect(fresh.portrait.firstRequest == nil)
        settings.setPureTavern(false, sessionID: f.id)
        fresh = try f.queue(fresh)
        #expect(fresh.portrait.firstRequest == .pending)
        #expect(f.pending().isEmpty)
        var complete = fresh
        complete.dossier.gender = "女"
        let edited = try Store.editPerson(sessionID: f.id, expected: fresh, replacement: complete, turn: 2, defaults: f.defaults)
        #expect(f.pending() == [edited])
        #expect(Store.load(sessionID: f.id, defaults: f.defaults).filter { $0.portrait.firstRequest != nil }.count == 1)
        let fork = UUID()
        Store.clone(from: f.id, to: fork, maxTurnIndex: 2, defaults: f.defaults)
        #expect(Store.portraitCandidates(sessionID: fork, profile: nil, stylePreset: nil, defaults: f.defaults).isEmpty)
        Store.save([edited], sessionID: fork, defaults: f.defaults) // The timeline republishes its projection after cloning.
        #expect(Store.load(sessionID: fork, defaults: f.defaults).first?.portrait.firstRequest == .restored)
        #expect(f.pending() == [edited])
    }

    @Test func openingTargetsKnownCompanionsWithoutPromotingSameNameOrLeakingHiddenPeople() throws {
        let f = try Fixture()
        defer { f.remove() }
        let companion = StoryOpeningCompanion(enabled: true, name: "云", gender: "女", age: "二十岁", race: "人族", appearance: "银发")
        let profile = StoryCharacterProfile(gender: "男", age: "十九岁", companion: companion)
        let session = StorySession(id: f.id, bookID: "fixture", versionID: "v1", bookTitle: "合成开局", roleKind: .original,
                                   roleName: "青", premise: "", opening: "渡船", presetID: nil, createdAt: Date(), profile: profile)
        var hidden = f.person("未揭露")
        hidden.dossier.isKnown = false
        let sameName = f.person("青")
        var archived = f.person("收纳")
        archived.dossier.isArchived = true
        var lost = f.person("传闻身死")
        lost.dossier.life = .rumoredDead
        Store.save([hidden, sameName, archived, lost], sessionID: f.id, defaults: f.defaults)
        let pure = StorySession(id: f.id, bookID: "", versionID: "", bookTitle: "", roleKind: .original, roleName: "青",
                                premise: "", opening: "", presetID: nil, createdAt: Date(), profile: profile)
        try Store.prepareFirstPortraits(sessionID: f.id, changedIDs: [sameName.id], turn: 0,
                                        openingSession: pure, defaults: f.defaults)
        #expect(f.pending(profile: profile).isEmpty)
        try Store.prepareFirstPortraits(sessionID: f.id, changedIDs: [hidden.id, archived.id, lost.id], turn: 0,
                                        openingSession: session, defaults: f.defaults)
        let pending = f.pending(profile: profile)
        #expect(pending.count == 2 && pending.first?.id == f.id)
        #expect(pending.last?.name == "云" && pending.last?.dossier.gender == "女")
        var hero = try #require(pending.first)
        #expect(hero.portraitIdentityDescription(profile: profile).contains("十九岁"))
        hero.dossier.gender = "女"
        hero.dossier.setLocked(true, for: .gender)
        #expect(Generator.characterPortraitPrompt(for: hero, stylePrompt: "", profile: profile, language: .chinese).contains("性别：女"))
        #expect(Generator.characterPortraitPrompt(for: hero, stylePrompt: "", profile: profile, language: .english).contains("Gender: 女"))
        hero.bodyIdentity = UUID()
        #expect(!hero.portraitIdentityDescription(profile: profile).contains("十九岁"))
        var cast = StoryCast(session: session)
        let alternate = StoryPersona(name: "青")
        cast.personas.append(alternate)
        var switched = profile
        switched.cast = cast
        let persona = Sheet(id: alternate.id, name: "青", isProtagonist: true)
        #expect(persona.portraitIdentityDescription(profile: switched).isEmpty)
        #expect(!persona.isActivePortraitOwner(profile: switched))
        switched.cast?.personaID = alternate.id
        #expect(persona.isActivePortraitOwner(profile: switched))
        #expect(!f.pending(profile: switched).contains { $0.id == f.id })
        #expect(try f.stored(sameName.id) == sameName)
        #expect(try f.stored(hidden.id) == hidden)
        #expect(Generator.characterPortraitPrompt(for: hidden, stylePrompt: "云").isEmpty)
    }

    @Test func primaryProfileQueuesOnlyItsOwnFirstPortraitAfterSameNamePersonaWasSaved() throws {
        let f = try Fixture()
        defer { f.remove() }
        var cast = StoryCast(playerName: "青", isPureTavern: false)
        cast.personas[0].usesCharacterProfile = true
        let other = StoryPersona(name: "青")
        cast.personas.append(other)
        let profile = cast.applying(to: .init(gender: "女", age: "二十岁"))
        let alternate = Sheet(id: other.id, name: "青", isProtagonist: true)
        StoryImageRuntimeSettings.setAutoPortraitEnabled(false, defaults: f.defaults)
        let saved = try Store.editPerson(sessionID: f.id, expected: nil, replacement: alternate, turn: 1, defaults: f.defaults)
        #expect(saved.portrait.firstRequest == nil)
        StoryImageRuntimeSettings.setAutoPortraitEnabled(true, defaults: f.defaults)
        let targets = try Store.prepareFirstPortraits(sessionID: f.id, changedIDs: [f.id], turn: 2,
            newProtagonistName: "青", profile: profile, defaults: f.defaults)
        #expect(targets == [f.id])
        #expect(f.pending(profile: profile).map(\.id) == [f.id])
        #expect(try f.stored(other.id) == saved)
        let fork = UUID()
        let legacy = Sheet(name: "青", isProtagonist: true)
        Store.save([saved, legacy], sessionID: fork, defaults: f.defaults)
        let resolved = try Store.prepareFirstPortraits(sessionID: fork, changedIDs: [fork], turn: 3,
            newProtagonistName: "青", profile: profile, defaults: f.defaults)
        #expect(resolved == [legacy.id])
        #expect(Store.load(sessionID: fork, defaults: f.defaults).count == 2)
        let hiddenID = UUID()
        var hidden = legacy
        hidden.dossier.isKnown = false
        Store.save([saved, hidden], sessionID: hiddenID, defaults: f.defaults)
        try Store.prepareFirstPortraits(sessionID: hiddenID, changedIDs: [hiddenID], turn: 3,
            newProtagonistName: "青", profile: profile, defaults: f.defaults)
        #expect(Store.load(sessionID: hiddenID, defaults: f.defaults) == [saved, hidden])
    }

    @Test func firstIdentityUsesActualDossierAndSurvivesTimeStyleAndFileLoss() async throws {
        let f = try Fixture()
        defer { f.remove() }
        var person = f.person()
        var settings = StoryWorldSettings()
        settings.portraitPrompt = "桥头侧光，素色背景"
        settings.save(defaults: f.defaults)
        person.appearanceTokens = "性别＝男，Gender: M，男子、白发、青色玉佩、女扮男装"
        person.notes = "旧档误记为男性；性别：男，五十岁，白发，穿青袍；爱笑"
        let ready = try f.queue(person)
        var drawn = try await f.generate(ready, automatic: true)
        let sent = await f.wire.submissions
        try #require(sent.count == 1)
        let payload = try #require(try JSONSerialization.jsonObject(with: sent[0]) as? [String: Any])
        let prompt = try #require(payload["prompt"] as? String)
        #expect(prompt.contains(settings.portraitPrompt) && !prompt.contains("85mm"))
        for value in ["性别：女", "年龄：二十二岁", "种族：人族", "左颊梨涡", "红衣", "青色玉佩", "乌发"] {
            #expect(prompt.contains(value))
        }
        #expect(prompt.contains("爱笑") && prompt.contains("女扮男装"))
        #expect(prompt.contains("性别＝女") && prompt.contains("Gender: F"))
        #expect(!prompt.contains("性别＝男") && !prompt.contains("Gender: M"))
        for value in ["主角专属身份", "五十岁", "非公开背景", "男子", "白发", "男性", "性别：男", "青袍"] { #expect(!prompt.contains(value)) }
        #expect(payload["reference_images"] == nil)
        #expect(drawn.portrait.accepted?.prompt == prompt)
        let original = try #require(drawn.portraitReferencePath)
        settings.portraitPrompt = "改用窗边灯光"
        settings.save(defaults: f.defaults)
        drawn.dossier.hairColor = "永久白发"
        drawn.dossier.age = "三百岁"
        drawn.outfitTokens = "雨衣"
        drawn.appearanceTokens = "临时化形成狐"
        let changed = try f.queue(drawn)
        #expect(changed.portraitReferencePath == original)
        #expect(Store.portraitCandidates(sessionID: f.id, profile: nil, stylePreset: StoryImageStylePreset.builtInPresets[1],
                                         pendingOnly: false, defaults: f.defaults).isEmpty)
        do {
            _ = try await f.generate(changed, automatic: true)
            Issue.record("A changed look must not trigger automatic redrawing")
        } catch is CancellationError {}
        try FileManager.default.removeItem(atPath: original)
        #expect(changed.portraitReferencePath == nil)
        #expect(f.pending().isEmpty)
        do {
            _ = try await f.generate(changed, method: .retainIdentity)
            Issue.record("Missing references must not silently become a text-only request")
        } catch StoryPortraitIssue.missing {}
        #expect(await f.wire.submissions.count == 1)
    }

    @Test func replacementNeedsOneDecisionAndBranchesKeepTheirOwnIdentity() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let person = f.person()
        Store.upsert(person, sessionID: f.id, defaults: f.defaults)
        let bound = Store.bindReferenceImage(sessionID: f.id, characterID: person.id, name: person.name,
                                             referenceImagePath: f.old.path, effectiveTurnIndex: 1, defaults: f.defaults)
        let original = try f.apply(.lock(true), bound, turn: 1)
        var changed = original
        changed.bodyIdentity = UUID()
        changed.effectiveTurnIndex = 2
        changed.automaticTurn = 2
        changed.dossier.face = "新身体的面孔"
        Store.save([changed], sessionID: f.id, defaults: f.defaults)
        #expect(changed.portraitNeedsConsent && changed.portraitReferencePath == nil)
        #expect(Store.resolveSceneVisualContext(for: "青禾", sheets: [changed]).referenceImagePaths.isEmpty)
        let offered = try f.apply(.offered, changed, turn: 2)
        #expect(try f.stored(person.id).portraitNeedsConsent == false)
        #expect(throws: StoryPortraitIssue.stale) { try f.apply(.offered, offered, turn: 2) }
        let declined = try f.apply(.decline, offered, turn: 2)
        #expect(!declined.portraitNeedsConsent && declined.portraitRequiresApproval)
        do {
            _ = try await f.generate(declined)
            Issue.record("A manual request cannot skip the body decision")
        } catch StoryPortraitIssue.differentBody {}
        let approved = try f.apply(.approve, declined, turn: 3)
        #expect(!approved.portraitRequiresApproval && approved.portraitReferencePath == nil)
        #expect(throws: StoryPortraitIssue.stale) { try f.apply(.approve, approved, turn: 3) }
        #expect(await f.wire.submissions.isEmpty)
        let adopted = try await f.generate(approved, turn: 3)
        #expect(await f.wire.submissions.count == 1)
        let request = try #require(await f.wire.submissions.first)
        let body = try #require(try JSONSerialization.jsonObject(with: request) as? [String: Any])
        #expect(body["reference_images"] == nil)
        #expect((body["prompt"] as? String)?.contains("新身体的面孔") == true)
        let earlier = try #require(adopted.portrait.history.first)
        #expect(earlier.path == f.old.path && earlier.bodyID == nil)
        let replacementPath = try #require(adopted.portraitReferencePath)
        #expect(replacementPath != f.old.path && !adopted.portraitLocked)
        #expect(throws: StoryPortraitIssue.differentBody) { try f.apply(.restore(earlier.id), adopted, turn: 3) }
        let branch = UUID()
        Store.clone(from: f.id, to: branch, maxTurnIndex: 1, defaults: f.defaults)
        let fork = try #require(Store.load(sessionID: branch, defaults: f.defaults).first)
        #expect(fork == original && fork.portraitReferencePath == f.old.path && !fork.portraitNeedsConsent)
        let baseline = StorySceneProjection(facts: [], anchor: .init(), characters: [original], world: .init(),
                                            divergence: .init(), prompts: [], scriptData: nil, worldCursor: nil)
        var edited = baseline
        edited.characters = [adopted]
        edited.invalidateAnalysis(from: 2, baseline: baseline)
        #expect(edited.characters == [original])
        var returned = adopted
        returned.bodyIdentity = nil
        #expect(returned.portraitReferencePath == f.old.path && returned.portraitLocked)
        #expect(!returned.portraitNeedsConsent)
        returned.bodyIdentity = adopted.bodyIdentity
        #expect(returned.portraitReferencePath == replacementPath && !returned.portraitLocked)
        returned.bodyIdentity = UUID()
        Store.upsert(returned, sessionID: f.id, defaults: f.defaults)
        let third = try f.apply(.approve, returned, turn: 4)
        do {
            _ = try await f.generate(third, turn: 4, reject: 400, allowSizeFallback: true)
            Issue.record("A replacement body gets only one submission, including on HTTP 400")
        } catch StoryModelTransportError.http(400) {}
        #expect(await f.wire.submissions.count == 2)
        #expect(try f.stored(returned.id).portraitReferencePath == nil)
        #expect(f.pending().isEmpty)
    }

    @Test func correctionNeverUsesOldImageAndRestyleRequiresTheAdoptedFace() async throws {
        let f = try Fixture()
        defer { f.remove() }
        var person = f.person()
        person.referenceImagePath = f.old.path
        Store.upsert(person, sessionID: f.id, defaults: f.defaults)
        let candidate = try await f.generate(person, candidate: true, turn: 2)
        #expect(candidate.portraitReferencePath == f.old.path)
        let fixed = try f.apply(.adoptCandidate, candidate, turn: 2)
        let locked = try f.apply(.lock(true), fixed, turn: 2)
        do {
            _ = try await f.generate(locked)
            Issue.record("Locked identity was overwritten")
        } catch StoryPortraitIssue.locked {}
        let unlocked = try f.apply(.lock(false), locked, turn: 3)
        let restyled = try await f.generate(unlocked, method: .restyle, styling: "换上青衫", candidate: true, turn: 3)
        let sent = await f.wire.submissions
        let requests = await f.wire.requests
        try #require(sent.count == 2 && requests.count == 2)
        let first = try #require(try JSONSerialization.jsonObject(with: sent[0]) as? [String: Any])
        #expect(requests[0].url?.path.hasSuffix("/v1/images/generations") == true)
        #expect(first["reference_images"] == nil)
        #expect(requests[1].url?.path.hasSuffix("/v1/images/edits") == true)
        let secondParsed = try StoryMultipartRequestParser.parse(requests[1])
        #expect(secondParsed.images == [f.photo])
        let text = try #require(secondParsed.fields["prompt"])
        #expect(text.contains("换上青衫") && !text.contains("红衣"))
        #expect(restyled.portraitCandidate?.prompt == text && restyled.portraitCandidate?.referenceReceipt?.accepted == true)
        let discarded = try f.apply(.discardCandidate, restyled, turn: 3)
        #expect(discarded.portraitCandidate == nil && discarded.portraitReferencePath == unlocked.portraitReferencePath)
        let prior = try #require(discarded.portrait.history.first)
        let restored = try f.apply(.restore(prior.id), discarded, turn: 4)
        #expect(restored.portraitReferencePath == f.old.path)
        #expect(restored.portrait.history.last?.path == fixed.portraitReferencePath)
    }

    @Test func rejectedReferenceDoesNotSilentlyRetryOrOverwriteAcceptedPhoto() async throws {
        let f = try Fixture()
        defer { f.remove() }
        var person = f.person()
        person.referenceImagePath = f.old.path
        Store.upsert(person, sessionID: f.id, defaults: f.defaults)
        do {
            _ = try await f.generate(person, method: .retainIdentity, reject: 422)
            Issue.record("An unsupported reference requires an explicit new decision")
        } catch StoryPortraitIssue.rejected(422) {}
        let updated = try f.stored(person.id)
        #expect(updated.portraitReferencePath == f.old.path)
        #expect(updated.portraitFailure?.contains("422") == true)
        #expect(updated.portrait.failedMethod == .retainIdentity)
        let retry = try #require(updated.portraitRetry)
        var swapped = updated
        swapped.bodyIdentity = UUID()
        #expect(swapped.portraitRetry == nil)
        #expect(await f.wire.submissions.count == 1)
        let suite = f.suite
        do {
            _ = try await f.generate(updated, method: .retainIdentity, before: {
                if let defaults = UserDefaults(suiteName: suite) {
                    StoryInlineImageGuidance.setSendReferenceImages(false, defaults: defaults)
                }
            })
            Issue.record("A queued reference request outlived its permission")
        } catch StoryPortraitIssue.referencesDisabled {}
        #expect(await f.wire.submissions.count == 1)
        let failed = try f.stored(person.id)
        #expect(failed.portraitReferencePath == f.old.path)
        #expect(failed.portraitRetry != nil && failed.portraitRetry != retry)
        StoryInlineImageGuidance.setSendReferenceImages(true, defaults: f.defaults)
        let earlierPhoto = f.old
        do {
            _ = try await f.generate(failed, method: .retainIdentity, before: {
                try? FileManager.default.removeItem(at: earlierPhoto)
            })
            Issue.record("An image removed during queueing was still sent")
        } catch StoryPortraitIssue.missing {}
        #expect(await f.wire.submissions.count == 1)
        #expect(try f.stored(person.id).portraitReferencePath == nil)

        let cdn = try Wire(image: f.photo)
        do {
            _ = try await Generator.generateDetailed(prompt: "合成画面", referenceImagePaths: [],
                                                     referenceImageData: [f.photo], configuration: f.config,
                                                     allowTextFallback: true, fetch: { try await cdn.brokenDownload($0) })
            Issue.record("The failed download was marked successful")
        } catch StoryModelTransportError.http(422) {}
        #expect(await cdn.submissions.count == 1)
        #expect(await cdn.downloads == 1)
    }

    @Test func switchingToASameNamePersonaBeforePortraitSubmissionSendsNothing() async throws {
        let files = try Fixture()
        let library = try EPUBLibraryFixture()
        defer { files.remove(); library.remove() }
        var cast = StoryCast(playerName: "青禾", isPureTavern: false)
        let other = StoryPersona(name: "青禾")
        cast.personas.append(other)
        let session = try await library.service.startStory(book: nil, roleKind: .original, roleName: "青禾",
                                                          premise: "", profile: cast.applying(to: .init()), title: "两种身份")
        let store = library.store
        let service = library.service
        let owner = try #require(StoryPeople.project(session: session, sheets: []).first)
        var first = owner
        first.dossier.gender = "女"
        first.dossier.age = "二十二岁"
        first.appearanceTokens = "银发"
        let subject = first
        let wire = files.wire
        let id = session.id
        Store.save([subject], sessionID: id, defaults: files.defaults)
        try await store.checkPortraitOwner(sessionID: id, person: subject, requiresEnhancements: true)
        var next = try #require(session.profile?.cast)
        next.personaID = other.id
        let changed = next
        do {
            _ = try await Generator.generateCharacterPortrait(
                for: subject, stylePrompt: "", configuration: files.config, sessionID: id, effectiveTurnIndex: 0,
                directory: files.dir, defaults: files.defaults, profile: session.profile, onSubmission: {
                    do { _ = try await service.updateStoryCast(changed, expected: session) }
                    catch { Issue.record("Persona switch failed in the fixture") }
                }, sourceCheck: {
                    try await store.checkPortraitOwner(sessionID: id, person: subject, requiresEnhancements: true)
                }, fetch: { request in try await wire.send(request) }
            )
            Issue.record("A queued job sent the previous persona's portrait")
        } catch StoryPortraitIssue.stale {}
        #expect(await wire.submissions.isEmpty)
        #expect(Store.load(sessionID: id, defaults: files.defaults) == [subject])
        let active = try await store.storyCastSnapshot(id)
        let roster = StoryPeople.project(session: active, sheets: [subject])
        #expect(roster.first?.id == other.id && roster.first?.dossier.gender.isEmpty == true)
    }

    @Test func changedFirstPortraitCanResumeOnlyOnTheUnsentSideOfTheTransport() async throws {
        for changedAfterSend in [false, true] {
            let f = try Fixture()
            defer { f.remove() }
            let queued = try f.queue(f.person())
            let session = f.id, suite = f.suite, wire = f.wire
            var revised = queued
            revised.dossier.hairColor = "白发"
            let corrected = revised
            do {
                _ = try await Generator.generateCharacterPortrait(
                    for: queued, stylePrompt: "", configuration: f.config, sessionID: session, effectiveTurnIndex: 1,
                    directory: f.dir, defaults: f.defaults, automatic: true,
                    onSubmission: {
                        guard !changedAfterSend, let defaults = UserDefaults(suiteName: suite) else { return }
                        do {
                            try Store.editPerson(sessionID: session, expected: queued, replacement: corrected, turn: 1, defaults: defaults)
                        } catch { Issue.record("The queued person could not be corrected") }
                    }, sourceCheck: {
                        let defaults = try #require(UserDefaults(suiteName: suite))
                        let latest = try #require(Store.load(sessionID: session, defaults: defaults).first)
                        if latest.replacesQueuedPortrait(queued, sessionID: session, priorProfile: nil, profile: nil) {
                            throw StoryPortraitIssue.stale
                        }
                        if changedAfterSend, !(await wire.submissions).isEmpty { throw StoryPortraitIssue.stale }
                    }, fetch: { request in try await wire.send(request) }
                )
                Issue.record("An obsolete photo was accepted")
            } catch StoryPortraitIssue.stale {}
            let current = try f.stored(queued.id)
            #expect(current.portraitDisplayPath == nil && current.portraitFailure == nil)
            #expect(current.replacesQueuedPortrait(queued, sessionID: session, priorProfile: nil, profile: nil) == !changedAfterSend)
            if changedAfterSend {
                #expect(await wire.submissions.count == 1)
                #expect(f.pending().isEmpty && current.portrait.firstRequest == .attempted)
            } else {
                #expect(await wire.submissions.isEmpty)
                let latest = try #require(f.pending().first)
                let result = try await f.generate(latest, automatic: true)
                #expect(result.portrait.accepted?.prompt?.contains("白发") == true)
                #expect(await wire.submissions.count == 1)
            }
        }
    }

    @Test func successiveEditsAtFirstPortraitHandoffsKeepOnlyOneSubmission() throws {
        let f = try Fixture()
        defer { f.remove() }
        let initial = try f.queue(f.person())
        func edit(_ person: Sheet, color: String) throws -> Sheet {
            var next = person
            next.dossier.hairColor = color
            try Store.editPerson(sessionID: f.id, expected: person, replacement: next, turn: 1, defaults: f.defaults)
            return try f.stored(person.id)
        }
        func begin(_ person: Sheet) throws {
            let stored = try Store.beginPortrait(person, sessionID: f.id, profile: nil, stylePreset: nil,
                                                automatic: true, defaults: f.defaults)
            #expect(stored)
        }
        func check(_ person: Sheet) throws {
            try Store.checkPortraitAdmission(person, sessionID: f.id, profile: nil, stylePreset: nil,
                                             wasStored: true, automatic: true, defaults: f.defaults)
        }
        func send(_ person: Sheet) throws {
            try Store.willSendPortrait(person, sessionID: f.id, profile: nil, stylePreset: nil,
                                       wasStored: true, automatic: true, turn: 1, defaults: f.defaults)
        }
        let second = try edit(initial, color: "银发")
        #expect(throws: StoryPortraitIssue.stale) { try begin(initial) }
        try begin(second)
        let third = try edit(second, color: "金发")
        #expect(throws: StoryPortraitIssue.stale) { try check(second) }
        Store.endPortrait(second, sessionID: f.id)
        try begin(third)
        try check(third)
        let final = try edit(third, color: "白发")
        #expect(throws: StoryPortraitIssue.stale) { try send(third) }
        Store.endPortrait(third, sessionID: f.id)
        #expect(f.pending().map(\.id) == [final.id])
        try begin(final)
        defer { Store.endPortrait(final, sessionID: f.id) }
        try check(final)
        try send(final)
        #expect(throws: CancellationError.self) { try send(final) }
        let state = try f.stored(final.id)
        #expect(state.portrait.firstRequest == .attempted && state.dossier.hairColor == "白发")
    }

    @Test func disabledWhileQueuedAndFailedSubmissionCannotReplayOnReentry() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let queued = try f.queue(f.person())
        let suite = f.suite
        do {
            _ = try await f.generate(queued, automatic: true, before: {
                if let defaults = UserDefaults(suiteName: suite) {
                    StoryImageRuntimeSettings.setAutoPortraitEnabled(false, defaults: defaults)
                }
            })
            Issue.record("Queued work ignored a disabled automatic setting")
        } catch is CancellationError {}
        #expect(await f.wire.submissions.isEmpty)
        #expect(try f.stored(queued.id).portrait.firstRequest == .pending)
        Store.restoreAfterStoryEdit([queued], sessionID: f.id, defaults: f.defaults)
        #expect(try f.stored(queued.id) == queued)
        StoryImageRuntimeSettings.setAutoPortraitEnabled(true, defaults: f.defaults)
        let sessionID = f.id
        defer { StoryImageRuntimeSettings.setPureTavern(false, sessionID: sessionID) }
        do {
            _ = try await f.generate(queued, automatic: true, before: {
                StoryImageRuntimeSettings.setPureTavern(true, sessionID: sessionID)
            })
            Issue.record("An in-flight switch to pure mode must prevent dispatch")
        } catch is CancellationError {}
        #expect(await f.wire.submissions.isEmpty)
        StoryImageRuntimeSettings.setPureTavern(false, sessionID: sessionID)
        do {
            _ = try await f.generate(queued, automatic: true, reject: 400)
            Issue.record("Automatic work cannot retry with another size")
        } catch StoryModelTransportError.http(400) {}
        #expect(await f.wire.submissions.count == 1)
        let failed = try f.stored(queued.id)
        #expect(failed.portrait.firstRequest == .attempted && failed.portraitFailure != nil)
        try Store.prepareFirstPortraits(sessionID: f.id, changedIDs: [queued.id], turn: 2, defaults: f.defaults)
        #expect(f.pending().isEmpty)
        let recovered = try await f.generate(failed, turn: 2)
        #expect(recovered.portraitFailure == nil && recovered.portraitReferencePath != nil)
        #expect(failed.portraitRetry != nil && recovered.portraitRetry == nil)
        #expect(await f.wire.submissions.count == 2)
        Store.restoreAfterStoryEdit([queued], sessionID: f.id, defaults: f.defaults)
        #expect(f.pending().isEmpty)
        #expect(try f.stored(queued.id).portrait.firstRequest == .restored)
        Store.clear(sessionID: f.id, defaults: f.defaults)
        Store.save([queued], sessionID: f.id, defaults: f.defaults)
        #expect(f.pending() == [queued])
    }

    @Test(.timeLimit(.minutes(1))) func pausedAutomaticImageDoesNotBlockManualOrOtherSessions() async throws {
        var policy = StoryTaskPolicy()
        policy.simultaneous = 1
        policy.imageBudget = 1
        let scheduler = StoryTaskScheduler(policy: policy)
        let limiter = StoryImageGenerationLimiter(maxConcurrent: 1)
        let paused = UUID(), other = UUID()
        await scheduler.pause(true, sessionID: paused)
        let waiting = Task {
            try await Generator.submitImage(sessionID: paused, turn: 1, portrait: true, automatic: true,
                                            scheduler: scheduler, limiter: limiter, save: { $0 }) { Data([1]) }
        }
        defer { waiting.cancel() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while await scheduler.snapshot(sessionID: paused, turn: 1).waiting == 0 {
            try Task.checkCancellation()
            guard clock.now < deadline else { throw StoryTaskProblem.timeout }
            await Task.yield()
        }
        try #require(await limiter.activeCount() == 0)
        let manual = try await Generator.submitImage(sessionID: paused, turn: 1, portrait: true, automatic: false,
                                                     scheduler: scheduler, limiter: limiter, save: { $0 }) { Data([2]) }
        let otherStory = try await Generator.submitImage(sessionID: other, turn: 1, portrait: false, automatic: true,
                                                         scheduler: scheduler, limiter: limiter, save: { $0 }) { Data([3]) }
        #expect(manual == Data([2]) && otherStory == Data([3]))
        #expect(await scheduler.snapshot(sessionID: paused, turn: 1).imageAttempts == 0)
        #expect(await scheduler.snapshot(sessionID: other, turn: 1).imageAttempts == 1)
        await scheduler.pause(false, sessionID: paused)
        #expect(try await waiting.value == Data([1]))
        #expect(await scheduler.snapshot(sessionID: paused, turn: 1).imageAttempts == 1)
        #expect(await limiter.activeCount() == 0)
    }

    @Test func firstPortraitBatchIsScopedToTheTriggerAndARejectedRequestNeverBlocksTheRest() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let stale = try f.queue(f.person("旧档待处理"))
        let first = f.person("青衫客"), second = f.person("乐师"), last = f.person("商贩")
        var chosen = f.person("旅人")
        chosen.referenceImagePath = f.old.path
        var locked = f.person("堂倌")
        locked.locked = false
        var changed = f.person("说书人")
        changed.bodyIdentity = UUID()
        let introduced = [first, second, last, chosen, locked, changed]
        for person in introduced { Store.upsert(person, sessionID: f.id, defaults: f.defaults) }
        let targets = try Store.prepareFirstPortraits(sessionID: f.id, changedIDs: Set(introduced.map(\.id)), turn: 2,
                                                       defaults: f.defaults)
        func ready(_ ids: Set<UUID>) -> [Sheet] {
            Store.portraitCandidates(sessionID: f.id, profile: nil, stylePreset: nil, targetIDs: ids, defaults: f.defaults)
        }
        #expect(ready([]).isEmpty)
        let group = ready(targets)
        #expect(group.map(\.id) == [first.id, second.id, last.id])
        for sheet in group {
            do {
                _ = try await f.generate(sheet, automatic: true, turn: 2, reject: sheet.id == first.id ? 503 : nil)
                #expect(sheet.id != first.id)
            } catch StoryModelTransportError.http(503) {
                #expect(sheet.id == first.id)
            }
        }
        #expect(await f.wire.submissions.count == 3)
        #expect(try f.stored(first.id).portraitFailure != nil)
        let paths = try [second, last].compactMap { try f.stored($0.id).portraitDisplayPath }
        #expect(Set(paths).count == 2)
        #expect(try f.stored(chosen.id).referenceImagePath == f.old.path)
        #expect(try f.stored(locked.id).portraitDisplayPath == nil)
        #expect(try f.stored(changed.id).portraitNeedsConsent)
        #expect(ready(targets).isEmpty && ready([]).isEmpty)
        #expect(try f.stored(stale.id) == stale)
    }

    // A provider can answer even when the player gets no portrait. The
    // task receipt must follow the durable result, without another POST.
    @Test func portraitReceiptsDistinguishDecodeDownloadFileAndLinkFailuresFromDelivery() async throws {
        for expected in [StoryRequestDiagnostic.Stage.portraitDecode, .portraitDownload, .portraitFile, .portraitLink] {
            let f = try Fixture()
            defer { f.remove() }
            let queued = try f.queue(f.person())
            let trace = StoryRequestTrace()
            let scheduler = StoryTaskScheduler(policy: .init())
            let wire = f.wire
            let result: Sheet?
            do {
                let output = try await Generator.$transportQueues.withValue((scheduler, StoryImageGenerationLimiter())) {
                    try await Generator.generateCharacterPortrait(
                        for: queued, stylePrompt: "海风", configuration: f.config, sessionID: f.id, effectiveTurnIndex: 1,
                        directory: expected == .portraitFile ? f.old : f.dir, defaults: f.defaults, automatic: true, trace: trace,
                        fetch: { request in
                            if expected == .portraitDownload { return try await wire.brokenDownload(request) }
                            let raw = try await wire.send(request)
                            return expected == .portraitDecode ? Data("{}".utf8) : raw
                        }
                    )
                }
                result = output.updatedSheet
                #expect(expected == .portraitLink)
            } catch {
                result = nil
                #expect(expected != .portraitLink)
                #expect(trace.evidence(for: error).stage == expected)
            }
            let receipt = await scheduler.snapshot(sessionID: f.id, turn: 1)
            #expect(receipt.entries.count == 1 && receipt.imageAttempts == 1)
            let entry = try #require(receipt.entries.first)
            #expect(entry.phase == (expected == .portraitLink ? .succeeded : .failed))
            #expect(trace.evidence().stage == expected && trace.evidence().delivery == .responded)
            #expect(trace.evidence().httpStatus == nil)
            #expect(await wire.submissions.count == 1)
            #expect(await wire.downloads == (expected == .portraitDownload ? 1 : 0))
            let saved = try f.stored(queued.id)
            if expected == .portraitLink {
                let path = try #require(saved.portraitDisplayPath)
                #expect(result?.portraitDisplayPath == path)
                #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == f.photo)
            } else {
                #expect(saved.portraitDisplayPath == nil && saved.portraitFailure != nil)
                #expect(try FileManager.default.contentsOfDirectory(atPath: f.dir.path) == ["previous.png"])
            }
            #expect(f.pending().isEmpty)
        }
    }

    @Test func lateResponseCannotUndoDossierEditsOrARewindToIdenticalData() async throws {
        enum Interruption: Sendable { case rewind, manualRename, appearance }
        for interruption in [Interruption.rewind, .manualRename, .appearance] {
            let f = try Fixture()
            defer { f.remove() }
            var actor = f.person("领航员")
            actor.firstPublicTitle = actor.name
            let queued = try f.queue(actor)
            let trace = StoryRequestTrace()
            let sessionID = f.id, suite = f.suite
            Store.save([queued], sessionID: sessionID, defaults: f.defaults)
            let wire = f.wire
            do {
                _ = try await Generator.generateCharacterPortrait(
                    for: queued, stylePrompt: "雨夜", configuration: f.config, sessionID: sessionID, effectiveTurnIndex: 1,
                    directory: f.dir, defaults: f.defaults, automatic: true, trace: trace,
                    fetch: { request in
                        let other = try #require(UserDefaults(suiteName: suite))
                        if interruption == .rewind {
                            Store.restoreAfterStoryEdit([queued], sessionID: sessionID, defaults: other)
                        } else {
                            var edited = try #require(Store.load(sessionID: sessionID, defaults: other).first)
                            if interruption == .manualRename {
                                var replacement = edited
                                replacement.aliases.append(edited.name)
                                replacement.name = "改名"
                                _ = try Store.editPerson(sessionID: sessionID, expected: edited, replacement: replacement,
                                                         turn: 1, defaults: other)
                            } else {
                                edited.dossier.hairColor = "银发"
                                Store.upsert(edited, sessionID: sessionID, defaults: other)
                            }
                        }
                        return try await wire.send(request)
                    }
                )
                Issue.record("An obsolete result replaced current state")
            } catch is CancellationError {}
            #expect(await wire.submissions.count == 1)
            let state = try f.stored(queued.id)
            #expect(state.referenceImagePath == nil)
            #expect(trace.evidence().stage == .portraitLink && trace.evidence().delivery == .responded)
            if interruption == .rewind {
                #expect(state.dossier == queued.dossier && state.portrait.firstRequest == .restored)
                #expect(f.pending().isEmpty)
            } else if interruption == .manualRename {
                #expect(state.name == "改名" && state.firstPublicTitle == nil)
            } else { #expect(state.dossier.hairColor == "银发") }
            #expect(try FileManager.default.contentsOfDirectory(atPath: f.dir.path) == ["previous.png"])
        }
    }

    @Test func importedPhotoIsLocalAndUnusableImagesNeverReplaceTheAdoptedOne() async throws {
        let f = try Fixture()
        defer { f.remove() }
        let input = try #require(CGImageSourceCreateWithData(f.photo as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(input, 0, nil))
        let tagged = NSMutableData()
        let output = try #require(CGImageDestinationCreateWithData(tagged, UTType.jpeg.identifier as CFString, 1, nil))
        let gps: [CFString: Any] = [
            kCGImagePropertyGPSLatitude: 1.25, kCGImagePropertyGPSLatitudeRef: "N",
            kCGImagePropertyGPSLongitude: 2.5, kCGImagePropertyGPSLongitudeRef: "E"
        ]
        CGImageDestinationAddImage(output, image, [kCGImagePropertyGPSDictionary: gps] as CFDictionary)
        try #require(CGImageDestinationFinalize(output))
        let taggedSource = try #require(CGImageSourceCreateWithData(tagged as CFData, nil))
        let before = try #require(CGImageSourceCopyPropertiesAtIndex(taggedSource, 0, nil) as? [CFString: Any])
        try #require(before[kCGImagePropertyGPSDictionary] != nil)
        let photo = try StoryPortraitFiles.renderPhoto(tagged as Data, requested: 8)
        let source = try #require(CGImageSourceCreateWithData(photo as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        #expect(properties[kCGImagePropertyPixelHeight] as? Int == 8)
        #expect(properties[kCGImagePropertyGPSDictionary] == nil)
        let queued = try f.queue(f.person())
        let candidate = try await Generator.importPortraitCandidate(data: photo, sheet: queued, sessionID: f.id, turn: 1,
                                                                    directory: f.dir, defaults: f.defaults)
        #expect(candidate.portraitReferencePath == nil && candidate.portraitCandidate?.method == .upload)
        let adopted = try f.apply(.adoptCandidate, candidate, turn: 2)
        let file = try #require(adopted.portraitReferencePath)
        #expect(try Data(contentsOf: URL(fileURLWithPath: file)) == photo)
        do {
            _ = try await Generator.importPortraitCandidate(data: Data("not an image".utf8), sheet: adopted, sessionID: f.id,
                                                           turn: 3, directory: f.dir, defaults: f.defaults)
            Issue.record("Invalid input was bound")
        } catch StoryPortraitIssue.invalidImage {}
        #expect(try f.stored(adopted.id) == adopted)
        #expect(await f.wire.submissions.isEmpty)
    }
}
