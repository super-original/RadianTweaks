import Foundation
import FoundationModels

@main struct Tests {
    static func main() async throws {
        try await testChunking()
        try await testRankingIncludingTail()
        try await testBudgetMeasurementAndFitting()
        try await testSourceVerificationAndFinalize()
        try await testCancellationSafety()
        testErrorMapping()
        print("✓ PageAnswer deterministic tests")

        if CommandLine.arguments.contains("--live") {
            try await testLiveModelSmoke()
        } else if CommandLine.arguments.contains("--browser-roles") {
            try await testBrowserRoles()
        }
    }

    private static func testChunking() async throws {
        let short = "Hello world."
        let shortChunks = try PageAnswer.chunk(short)
        precondition(shortChunks.count == 1)
        precondition(shortChunks[0].text == short)

        var paragraphs: [String] = []
        for i in 0..<40 {
            paragraphs.append("Section \(i): " + String(repeating: "alpha beta gamma delta ", count: 12) + "end\(i).")
        }
        let longText = paragraphs.joined(separator: "\n\n")
        let chunks = try PageAnswer.chunk(longText, maxLength: 500, overlap: 100)
        precondition(chunks.count > 15)
        precondition(chunks.last!.text.contains("end39."))
        precondition(chunks.last!.range.upperBound == longText.endIndex)
        for chunk in chunks {
            precondition(longText[chunk.range] == chunk.text)
            precondition(chunk.text.count <= 500)
        }

        // Giant unbroken single line with no spaces or newlines, ending with a tail marker.
        let wall = String(repeating: "x", count: 5000) + "TAILMARKER"
        let wallChunks = try PageAnswer.chunk(wall, maxLength: 400, overlap: 80)
        precondition(wallChunks.count > 10)
        precondition(wallChunks.last!.text.hasSuffix("TAILMARKER"))
        precondition(wallChunks.allSatisfy { $0.text.count <= 400 })
    }

    private static func testRankingIncludingTail() async throws {
        var filler: [String] = []
        for i in 0..<80 {
            filler.append("Chapter \(i). This page describes general configuration settings and common runtime defaults for the browser.")
        }
        let tail = "Appendix Z: The emergency rollback port is 9443 and requires TLS mutual authentication."
        let longPage = (filler + [tail]).joined(separator: "\n\n")
        let chunks = try PageAnswer.chunk(longPage, maxLength: 600, overlap: 120)
        let ranked = try PageAnswer.rankChunks(chunks, question: "What is the emergency rollback port?")
        precondition(!ranked.isEmpty)
        precondition(chunks[ranked[0]].text.contains("9443"), "Expected tail chunk to rank first, got: \(chunks[ranked[0]].text)")

        // Zero-match fallback still surfaces both the opening and the tail first.
        let fallbackRanked = try PageAnswer.rankChunks(chunks, question: "Summarize zyxwvutsrq")
        precondition(fallbackRanked.count == chunks.count)
        precondition(fallbackRanked[0] == 0)
        precondition(fallbackRanked[1] == chunks.count - 1)

        // Phrase and multi-term coverage beat repeated single-term spam.
        let spam = "Timeout timeout timeout timeout timeout timeout timeout timeout."
        let exact = "The default request timeout value is 45 seconds when connecting."
        let pairChunks = try PageAnswer.chunk(spam + "\n\n" + exact, maxLength: 100, overlap: 0)
        let pairRanked = try PageAnswer.rankChunks(pairChunks, question: "What is the default request timeout value?")
        precondition(pairChunks[pairRanked[0]].text.contains("45 seconds"))

        // Plural stemming and CJK bigram matching.
        let stemChunks = try PageAnswer.chunk(
            "General overview without relevant info.\n\nRefund policies allow full returns within 14 days.",
            maxLength: 60,
            overlap: 0
        )
        let stemRanked = try PageAnswer.rankChunks(stemChunks, question: "What is the refund policy?")
        precondition(stemChunks[stemRanked[0]].text.contains("14 days"))

        let cjkChunks = try PageAnswer.chunk(
            "ここは一般的な説明です。\n\n緊急時のポート番号は九四四三です。",
            maxLength: 20,
            overlap: 0
        )
        let cjkRanked = try PageAnswer.rankChunks(cjkChunks, question: "ポート番号は何ですか")
        precondition(cjkChunks[cjkRanked[0]].text.contains("ポート番号"))

        // Morphological stemming (billed/billing, cancelled/canceling, tries/try).
        let morphChunks = try PageAnswer.chunk(
            "General overview without relevant info.\n\nCancelled orders stop automatic billing before renewal.",
            maxLength: 60,
            overlap: 0
        )
        let morphRanked = try PageAnswer.rankChunks(morphChunks, question: "How does canceling affect billed orders?")
        precondition(morphChunks[morphRanked[0]].text.contains("Cancelled orders"))

        // Low-overlap paraphrase ranking on a long page with middle-of-page needles.
        let fillerTopics = [
            "Keyboard shortcuts allow quick navigation across tabs, split panes, and command palettes. Custom bindings can be stored in JSON profiles.",
            "Rendering uses a GPU-accelerated compositor with separate sandboxed processes for media decoding, network fetches, and extensions.",
            "Typography controls let readers adjust minimum font sizes, line spacing, and automatic contrast enhancement across bright pages.",
            "Download management queues large transfers with pause, resume, and integrity verification options for archive bundles.",
            "Developer tools expose DOM inspection, network waterfall timelines, memory snapshots, and JavaScript profiling utilities.",
            "Bookmark folders synchronize through end-to-end encrypted snapshots whenever devices reconnect after sleep mode."
        ]
        var mixedSections = (0..<120).map { "Section \($0): \(fillerTopics[$0 % fillerTopics.count])" }
        let needles: [(index: Int, question: String, text: String)] = [
            (47, "How much does it cost?", "Plans & Subscriptions: Starter is free for up to 3 teammates. Team plans are billed at $18 per seat monthly, or $180 annually."),
            (61, "Can I get my money back?", "Reimbursement Policy: First-time buyers requesting a return within 14 calendar days receive a full refund to the original card."),
            (79, "How long are activity logs kept?", "Retention Schedule: Security audit events are purged automatically after 90 days."),
            (91, "Does it work without internet?", "Offline Mode: Documents remain editable while disconnected and synchronize automatically once connectivity returns."),
            (96, "Why was the launch delayed?", "Schedule Update: Release 2.4 was postponed after QA uncovered a regression affecting SSO login.")
        ]
        for needle in needles {
            mixedSections[needle.index] = needle.text
        }
        let mixedPage = mixedSections.joined(separator: "\n\n")
        let mixedChunks = try PageAnswer.chunk(mixedPage, maxLength: 500, overlap: 80)
        for needle in needles {
            let paraphraseRanked = try PageAnswer.rankChunks(mixedChunks, question: needle.question)
            let topTenTexts = paraphraseRanked.prefix(10).map { mixedChunks[$0].text }
            precondition(
                topTenTexts.contains(where: { $0.contains(needle.text.prefix(24)) }),
                "Expected paraphrase needle in top 10 for '\(needle.question)'"
            )
        }

        // Neighbor promotion keeps the section right after a top hit ahead of weak matches.
        let neighborSections = [
            "Intro: General overview of the desktop browser.",
            "Rollback Details\nThis paragraph explains recovery steps.",
            "The emergency rollback port is 9443 with TLS enabled.",
            "Unrelated section discussing rollback metrics in charts.",
            "Another unrelated note mentioning minor settings."
        ]
        let neighborChunks = neighborSections.enumerated().map { idx, text in
            let start = neighborSections.prefix(idx).joined(separator: "\n\n").count + (idx > 0 ? 2 : 0)
            let s = neighborSections.joined(separator: "\n\n")
            let lo = s.index(s.startIndex, offsetBy: start)
            let hi = s.index(lo, offsetBy: text.count)
            return PageAnswer.Chunk(range: lo..<hi, text: text)
        }
        let neighborRanked = try PageAnswer.rankChunks(neighborChunks, question: "emergency port 9443")
        precondition(neighborRanked[0] == 2)
        precondition(neighborRanked.prefix(3).contains(1), "Expected immediate neighbor right after top hit, got: \(neighborRanked)")
    }

    private static func testBudgetMeasurementAndFitting() async throws {
        let contextSize = 200
        let expectedMaxResponse = PageAnswer.maxResponseTokens(for: contextSize)
        let expectedMargin = PageAnswer.outputMargin(for: contextSize)
        let instructionsTokens = 40
        let schemaTokens = 55
        let framingTokens = 10
        let budget = contextSize - expectedMargin

        var seenOptions: [GenerationOptions] = []
        let mockCounter: (String, GenerationOptions) async throws -> Int = { prompt, options in
            seenOptions.append(options)
            return instructionsTokens + schemaTokens + framingTokens + prompt.count
        }

        // Question + instructions + schema + margin overflow contextSize.
        var threwContext = false
        do {
            _ = try await PageAnswer.answer(
                question: String(repeating: "q", count: 100),
                text: "Short page.",
                contextSize: contextSize,
                tokenCounter: mockCounter,
                generator: { _, _ in
                    fatalError("generator must not run when context is too small")
                }
            )
        } catch PageAnswer.Failure.contextTooSmall(let required, let limit) {
            threwContext = required > limit && limit == contextSize
        }
        precondition(threwContext)

        // Full page fits within measured budget.
        let shortResult = try await PageAnswer.answer(
            question: "What port?",
            text: "Port is 8080.",
            contextSize: 400,
            tokenCounter: { prompt, _ in 60 + prompt.count },
            generator: { prompt, options in
                precondition(prompt.contains("Port is 8080."))
                precondition(options.maximumResponseTokens == PageAnswer.maxResponseTokens(for: 400))
                precondition(options.samplingMode == .greedy)
                return .init(source: "Port is 8080.", supported: true, answer: "The port is 8080.")
            }
        )
        precondition(shortResult.answer == "The port is 8080.")
        precondition(shortResult.source == "Port is 8080.")

        // Long page with tail answer selects the tail within the measured token limit.
        let longBody = (0..<50).map { "Filler section \($0) with ordinary documentation words." }.joined(separator: "\n\n")
        let tailFact = "Final release codename: Harbor."
        let longPage = longBody + "\n\n" + tailFact
        let longContext = 400
        let longMargin = PageAnswer.outputMargin(for: longContext)
        var measuredPromptTokens = 0
        let longCounter: (String, GenerationOptions) async throws -> Int = { prompt, _ in
            return 100 + (prompt.count / 2)
        }
        let longResult = try await PageAnswer.answer(
            question: "What is the final release codename?",
            text: longPage,
            contextSize: longContext,
            tokenCounter: longCounter,
            generator: { prompt, options in
                measuredPromptTokens = try await longCounter(prompt, options)
                precondition(prompt.contains(tailFact), "Tail fact must be included in selected prompt")
                precondition(measuredPromptTokens + longMargin <= longContext)
                return .init(source: tailFact, supported: true, answer: "The final release codename is Harbor.")
            }
        )
        precondition(longResult.source == tailFact)
        precondition(longPage.contains(longResult.source!))

        // Even a single oversized chunk gets trimmed around the densest match cluster, not a stray early word.
        let denseChunk = "TARGET appears casually here. " + String(repeating: "a", count: 300) + " TARGET=42 timeout limit " + String(repeating: "b", count: 300)
        var sawTrimmed = false
        let denseResult = try await PageAnswer.answer(
            question: "What is the TARGET timeout limit?",
            text: denseChunk,
            contextSize: 300,
            tokenCounter: { prompt, _ in 90 + prompt.count },
            generator: { prompt, options in
                let total = 90 + prompt.count
                precondition(total + PageAnswer.outputMargin(for: 300) <= 300)
                precondition(prompt.contains("TARGET=42 timeout limit"))
                sawTrimmed = true
                return .init(source: "TARGET=42 timeout limit", supported: true, answer: "TARGET is 42.")
            }
        )
        precondition(sawTrimmed)
        precondition(denseResult.source == "TARGET=42 timeout limit")

        // Verify exact options consistency passed to tokenCounter.
        precondition(!seenOptions.isEmpty)
        precondition(seenOptions.allSatisfy { $0.maximumResponseTokens == expectedMaxResponse && $0.samplingMode == .greedy })
        precondition(budget > 0)

        // Adjacent overlapping chunks merge cleanly without duplication.
        let mergeSource = "AAA BBB CCC DDD EEE FFF GGG HHH"
        let mergeChunks = [
            PageAnswer.Chunk(range: mergeSource.startIndex..<mergeSource.index(mergeSource.startIndex, offsetBy: 15), text: String(mergeSource.prefix(15))),
            PageAnswer.Chunk(range: mergeSource.index(mergeSource.startIndex, offsetBy: 8)..<mergeSource.endIndex, text: String(mergeSource.dropFirst(8)))
        ]
        let merged = PageAnswer.mergedExcerpts(for: [1, 0], chunks: mergeChunks, in: mergeSource)
        precondition(merged == [mergeSource])

        // Unexpected contextSizeExceeded from generator shrinks budget and retries cleanly.
        var attempts = 0
        let retryResult = try await PageAnswer.answer(
            question: "What is the key?",
            text: String(repeating: "filler ", count: 200) + "The key is Cobalt.",
            contextSize: 600,
            tokenCounter: { prompt, _ in 80 + prompt.count / 3 },
            generator: { prompt, _ in
                attempts += 1
                if attempts == 1 {
                    throw LanguageModelError.contextSizeExceeded(.init(contextSize: 600, tokenCount: 610, debugDescription: "too large"))
                }
                precondition(prompt.contains("Cobalt"))
                return .init(source: "The key is Cobalt.", supported: true, answer: "The key is Cobalt.")
            }
        )
        precondition(attempts == 2)
        precondition(retryResult.source == "The key is Cobalt.")

        // Empty question/page fail with actionable LocalizedError.
        for (q, t, expected) in [("   ", "Body", PageAnswer.Failure.emptyQuestion), ("Why?", " \n ", .emptyPage)] {
            do {
                _ = try await PageAnswer.answer(question: q, text: t)
                preconditionFailure("Expected failure \(expected)")
            } catch let failure as PageAnswer.Failure {
                precondition(failure == expected)
                precondition(!(failure.errorDescription ?? "").isEmpty)
            }
        }
    }

    private static func testSourceVerificationAndFinalize() async throws {
        let excerpt = "Server listens on port 8443\nwith TLS 1.3 enabled."
        let other = "Unrelated footnote."

        // Exact verbatim match.
        precondition(PageAnswer.verifySource("port 8443", in: [excerpt]) == "port 8443")

        // Outer quotation marks stripped while still returning exact verbatim substring.
        precondition(PageAnswer.verifySource("\u{201C}port 8443\u{201D}", in: [excerpt]) == "port 8443")
        precondition(PageAnswer.verifySource("\"TLS 1.3 enabled.\"", in: [excerpt]) == "TLS 1.3 enabled.")

        // Collapsed whitespace resolves back to the exact original substring (preserving newline).
        let matched = PageAnswer.verifySource("port 8443 with TLS 1.3", in: [excerpt])
        precondition(matched == "port 8443\nwith TLS 1.3")
        precondition(excerpt.contains(matched!))

        // Ellipsis omission, paraphrase, punctuation-only, or cross-excerpt span must return nil.
        precondition(PageAnswer.verifySource("Server ... enabled.", in: [excerpt]) == nil)
        precondition(PageAnswer.verifySource("Server \u{2026} enabled.", in: [excerpt]) == nil)
        precondition(PageAnswer.verifySource("Server uses port 9000", in: [excerpt]) == nil)
        precondition(PageAnswer.verifySource("...", in: [excerpt]) == nil)
        precondition(PageAnswer.verifySource("TLS 1.3 enabled. [...] Unrelated footnote.", in: [excerpt, other]) == nil)
        precondition(PageAnswer.verifySource("enabled.\n\nUnrelated", in: [excerpt, other]) == nil)

        // Markdown quote prefix, backticks, and smart punctuation resolve back to exact original text.
        let curlyExcerpt = "User\u{2019}s plan costs $18 \u{2014} billed monthly."
        precondition(PageAnswer.verifySource("> User's plan costs $18 - billed monthly.", in: [curlyExcerpt]) == curlyExcerpt)
        precondition(PageAnswer.verifySource("`port 8443`", in: [excerpt]) == "port 8443")

        // Concatenated verbatim sentences without ellipsis verify when every sentence exists in the excerpts,
        // returning the longest contiguous substring; adding any invented sentence fails verification.
        let multiExcerpt = "Index build takes roughly 45 minutes and locks writes. Unrelated note in between. Operations doubled the buffer to absorb up to 60 minutes of sign-ups."
        let stitched = "Index build takes roughly 45 minutes and locks writes. Operations doubled the buffer to absorb up to 60 minutes of sign-ups."
        precondition(PageAnswer.verifySource(stitched, in: [multiExcerpt]) == "Operations doubled the buffer to absorb up to 60 minutes of sign-ups.")
        let partiallyFake = "Index build takes roughly 45 minutes and locks writes. It always completes in under 10 minutes."
        precondition(PageAnswer.verifySource(partiallyFake, in: [multiExcerpt]) == nil)

        // Reproduce the mismatched citation even on Macs without a model.
        let intro = "Small tweaks for Radian, with a page of their own in its settings."
        let helper = "With Passkeys on, a small Safari window asks for them instead."
        precondition(PageAnswer.verifySource(intro.lowercased(), in: [intro]) == intro)
        let mismatch = try PageAnswer.finalize(
            draft: .init(source: helper, supported: true, answer: "Radian"),
            in: [intro, helper], question: "What browser does it support?")
        precondition(mismatch.source == nil && mismatch.answer != "Radian")

        // Unsupported draft always forces source = nil even if the model supplied text.
        let unsupported = try PageAnswer.finalize(
            draft: .init(source: "port 8443", supported: false, answer: "The page does not state the owner."),
            in: [excerpt]
        )
        precondition(unsupported.answer == PageAnswer.unsupportedFallback)
        let invented = try PageAnswer.finalize(
            draft: .init(source: "Fabricated quote", supported: true, answer: "Unsupported claim"), in: [excerpt])
        precondition(invented.source == nil && invented.answer != "Unsupported claim")
        precondition(unsupported.source == nil)

        let unsupportedEmpty = try PageAnswer.finalize(
            draft: .init(source: "port 8443", supported: false, answer: "   "),
            in: [excerpt]
        )
        precondition(unsupportedEmpty.answer == PageAnswer.unsupportedFallback)
        precondition(unsupportedEmpty.source == nil)

        // Supported draft with empty answer throws invalidResponse.
        var threwInvalid = false
        do {
            _ = try PageAnswer.finalize(draft: .init(source: "port 8443", supported: true, answer: " "), in: [excerpt])
        } catch PageAnswer.Failure.invalidResponse {
            threwInvalid = true
        }
        precondition(threwInvalid)
    }

    private static func testCancellationSafety() async throws {
        // Pre-cancelled task fails immediately without calling tokenCounter or generator.
        let task1 = Task { () -> (String, String?) in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PageAnswer.answer(
                question: "What?",
                text: "Some text.",
                contextSize: 1000,
                tokenCounter: { _, _ in preconditionFailure("tokenCounter must not run after cancellation") },
                generator: { _, _ in preconditionFailure("generator must not run after cancellation") }
            )
        }
        do {
            _ = try await task1.value
            preconditionFailure("Expected CancellationError")
        } catch is CancellationError {}

        // Task cancelled while generator is running still throws CancellationError even if generator returns normally.
        let task2 = Task { () -> (String, String?) in
            return try await PageAnswer.answer(
                question: "What?",
                text: "Some text.",
                contextSize: 1000,
                tokenCounter: { prompt, _ in 50 + prompt.count },
                generator: { _, _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    return .init(source: "Some text.", supported: true, answer: "Ignored.")
                }
            )
        }
        do {
            _ = try await task2.value
            preconditionFailure("Expected CancellationError")
        } catch is CancellationError {}

        // Task cancelled while generator throws a non-cancellation error still throws CancellationError.
        let task3 = Task { () -> (String, String?) in
            return try await PageAnswer.answer(
                question: "What?",
                text: "Some text.",
                contextSize: 1000,
                tokenCounter: { prompt, _ in 50 + prompt.count },
                generator: { _, _ in
                    withUnsafeCurrentTask { $0?.cancel() }
                    throw LanguageModelError.timeout(.init(debugDescription: "late timeout"))
                }
            )
        }
        do {
            _ = try await task3.value
            preconditionFailure("Expected CancellationError")
        } catch is CancellationError {}
    }

    private static func testErrorMapping() {
        for reason in [
            SystemLanguageModel.Availability.UnavailableReason.deviceNotEligible,
            .appleIntelligenceNotEnabled,
            .modelNotReady
        ] {
            let failure = PageAnswer.availabilityFailure(for: .unavailable(reason))
            precondition(failure != nil)
            precondition(!(failure!.errorDescription ?? "").isEmpty)
        }
        precondition(PageAnswer.availabilityFailure(for: .available) == nil)

        let mappedErrors: [Error] = [
            LanguageModelError.contextSizeExceeded(.init(contextSize: 4096, tokenCount: 5000, debugDescription: "overflow")),
            LanguageModelError.rateLimited(.init(resetDate: nil, debugDescription: "busy")),
            LanguageModelError.guardrailViolation(.init(debugDescription: "blocked")),
            LanguageModelError.refusal(.init(explanation: "nope", debugDescription: "refused")),
            LanguageModelError.unsupportedLanguageOrLocale(.init(languageCode: .english, debugDescription: "locale")),
            LanguageModelError.timeout(.init(debugDescription: "slow")),
            SystemLanguageModel.Error.assetsUnavailable(.init(debugDescription: "missing")),
            LanguageModelSession.Error.concurrentRequests,
            LanguageModelSession.Error.transcriptMutationWhileResponding,
            GeneratedContent.ParsingError(rawContent: "{}", debugDescription: "bad")
        ]
        for err in mappedErrors {
            let mapped = PageAnswer.mapError(err)
            guard let failure = mapped as? PageAnswer.Failure else {
                preconditionFailure("Expected PageAnswer.Failure for \(err), got \(mapped)")
            }
            precondition(!(failure.errorDescription ?? "").isEmpty)
        }
        precondition(PageAnswer.mapError(CancellationError()) is CancellationError)
    }

    private static func testBrowserRoles() async throws {
        // A verbatim passage about the helper browser does not identify the host.
        let readme = """
        RadianTweaks

        Small tweaks for Radian, with a page of their own in its settings.

        Unofficial, and not affiliated with Lustral Studio. Needs Apple silicon and macOS 27.

        Install

        Install Radian and open it once.

        Passkeys

        Apple only lets browsers it has approved use passkeys, and Radian isn't one yet. With Passkeys on, a small Safari window asks for them instead, with your passkeys from Apple Passwords. If Safari wasn't open, it closes again afterwards.
        """
        for (question, browser, evidence) in [
            ("what browser does it support", "Radian", "tweaks for Radian"),
            ("What browser handles passkeys?", "Safari", "Safari window")
        ] {
            let result = try await PageAnswer.answer(question: question, text: readme)
            print("live browser roles Q=\(question):", result)
            precondition(result.answer.contains(browser))
            guard let source = result.source, readme.contains(source), source.contains(evidence) else {
                preconditionFailure("The source must identify the browser’s role: \(result)")
            }
        }
    }

    private static func testLiveModelSmoke() async throws {
        let model = SystemLanguageModel.default
        guard model.isAvailable else {
            print("⊘ Skipping live FoundationModels smoke test (\(model.availability))")
            return
        }

        // 1. Supported answer in the tail of a long page exceeding contextSize (exercises chunking + ranking + token counting).
        let filler = (0..<700).map { "Section \($0): Routine release notes covering minor stability fixes, layout adjustments, and general browser maintenance items." }.joined(separator: "\n\n")
        let tail = "Appendix: The emergency rollback port is 9443 and requires mutual TLS authentication."
        let longPage = filler + "\n\n" + tail
        let longTokens = try await model.tokenCount(for: Prompt(longPage))
        precondition(longTokens > model.contextSize, "Expected test page (\(longTokens) tokens) to exceed contextSize (\(model.contextSize))")
        let supported = try await PageAnswer.answer(question: "What is the emergency rollback port?", text: longPage)
        print("live supported (pageTokens=\(longTokens)):", supported)
        precondition(supported.answer.contains("9443"), "Expected answer to mention 9443, got: \(supported.answer)")
        precondition(supported.source != nil && longPage.contains(supported.source!), "Expected verbatim source in page text, got: \(String(describing: supported.source))")

        // 2. Semantic paraphrase, arithmetic synthesis, and multi-sentence inference (low literal overlap).
        let pricingPage = """
        Acme Cloud Documentation

        Our platform keeps teams aligned on engineering roadmaps with real-time comments, timeline views, and automated status digests.

        Plans & Subscriptions
        Starter is free for up to 3 teammates. Team plans are billed at $18 per seat each month, or $180 per seat if paid annually. Nonprofit organizations receive a 40% discount upon verification.

        Billing Policies
        Charges occur automatically at the start of each cycle. You can end your membership anytime from Workspace Settings > Billing; access continues until the paid period runs out, and no future invoices are generated. Full reimbursements are issued within 14 days of your first charge if you are not satisfied. If a card fails, we retry three times over seven days before putting the workspace in read-only mode.

        Data & Security
        All customer records live in our Frankfurt, Germany facility and are encrypted with AES-256 at rest. Only workspace owners and designated administrators can export or inspect audit logs. Security events are purged automatically after 90 days.
        """
        let scatteredPage = """
        Release 4.2 Engineering Notes

        Deployment Windows
        Standard production rollouts happen every Tuesday at 09:00 UTC. Emergency hotfixes can bypass the weekly freeze with approval from two staff engineers.

        Database Migration
        The new index build takes roughly 45 minutes on the primary cluster and locks schema writes while running. During schema write locks, incoming sign-ups are queued in memory and processed once the lock lifts.

        Incident History
        Last month's rollout failed because a queue overflowed after 30 minutes of locked writes, dropping 1,200 new accounts.

        Capacity Update
        For Release 4.2, operations doubled the in-memory sign-up buffer so it can absorb up to 60 minutes of queued registrations without dropping traffic.
        """

        let paraphraseCases: [(question: String, page: String, check: (String) -> Bool)] = [
            ("How much does it cost for 5 people billed yearly?", pricingPage, { $0.contains("900") }),
            ("How do I stop being charged?", pricingPage, { $0.localizedCaseInsensitiveContains("Workspace Settings") || $0.localizedCaseInsensitiveContains("membership") }),
            ("Can I get my money back if I hate it?", pricingPage, { $0.contains("14") }),
            ("How long do you keep activity records?", pricingPage, { $0.contains("90") }),
            ("Where are my files physically stored?", pricingPage, { $0.localizedCaseInsensitiveContains("Frankfurt") }),
            ("Will the 45-minute migration drop sign-ups this time?", scatteredPage, { $0.contains("60") })
        ]
        var exactParrots = 0
        for item in paraphraseCases {
            let result = try await PageAnswer.answer(question: item.question, text: item.page)
            print("live paraphrase Q=\(item.question):", result)
            precondition(item.check(result.answer), "Unexpected answer for '\(item.question)': \(result.answer)")
            precondition(result.source != nil && item.page.contains(result.source!), "Expected verbatim source for '\(item.question)', got: \(String(describing: result.source))")
            if let source = result.source,
               result.answer.trimmingCharacters(in: .whitespacesAndNewlines) == source.trimmingCharacters(in: .whitespacesAndNewlines) {
                exactParrots += 1
            }
        }
        precondition(exactParrots == 0, "Expected synthesized answers without verbatim parroting, got \(exactParrots)")

        // 3. Long page (>contextSize) with middle-of-page low-overlap paraphrase needles.
        let longTopics = [
            "Keyboard shortcuts allow quick navigation across tabs, split panes, and command palettes. Custom bindings can be stored in JSON profiles.",
            "Rendering uses a GPU-accelerated compositor with separate sandboxed processes for media decoding, network fetches, and extensions.",
            "Typography controls let readers adjust minimum font sizes, line spacing, and automatic contrast enhancement across bright pages.",
            "Download management queues large transfers with pause, resume, and integrity verification options for archive bundles.",
            "Developer tools expose DOM inspection, network waterfall timelines, memory snapshots, and JavaScript profiling utilities.",
            "Bookmark folders synchronize through end-to-end encrypted snapshots whenever devices reconnect after sleep mode."
        ]
        var longMixed = (0..<420).map { "Section \($0): \(longTopics[$0 % longTopics.count]) Routine browser documentation entry." }
        longMixed.insert("Retention Schedule: Security audit events are purged automatically after 90 days.", at: 210)
        longMixed.insert("Schedule Update: Release 2.4 was postponed after QA uncovered a regression affecting SSO login.", at: 260)
        let longMixedPage = longMixed.joined(separator: "\n\n")
        let longMixedTokens = try await model.tokenCount(for: Prompt(longMixedPage))
        precondition(longMixedTokens > model.contextSize)
        for (q, expected) in [
            ("How long are activity logs kept?", "90"),
            ("Why was the launch delayed?", "SSO")
        ] {
            let result = try await PageAnswer.answer(question: q, text: longMixedPage)
            print("live long-paraphrase (tokens=\(longMixedTokens)) Q=\(q):", result)
            precondition(result.answer.localizedCaseInsensitiveContains(expected), "Expected '\(expected)' in '\(result.answer)'")
            precondition(result.source != nil && longMixedPage.contains(result.source!), "Expected verbatim source for '\(q)'")
        }

        // 4. Unsupported and hard near-miss unsupported questions return nil source.
        let unsupportedCases: [(String, String)] = [
            ("What is the founder's favorite color?", "Radian is a macOS browser built on Chromium. Settings live in Preferences."),
            ("What discount do students get?", pricingPage),
            ("What encryption algorithm is used for data in transit?", pricingPage),
            ("Does Starter include SSO?", pricingPage),
            ("How many engineers signed off on last month's rollout?", scatteredPage),
            ("When will Release 4.3 ship?", scatteredPage)
        ]
        for (q, page) in unsupportedCases {
            let unsupported = try await PageAnswer.answer(question: q, text: page)
            print("live unsupported Q=\(q):", unsupported)
            precondition(unsupported.source == nil, "Expected nil source for unsupported question '\(q)', got: \(String(describing: unsupported.source))")
            precondition(!unsupported.answer.isEmpty)
        }

        try await testBrowserRoles()

        // Measure actual prompt overhead tokens vs contextSize.
        let overhead = try await model.tokenCount(for: PageAnswer.makeTranscriptEntries(
            instructions: PageAnswer.instructions,
            prompt: PageAnswer.makePrompt(question: "Q?", excerpts: []),
            options: GenerationOptions(samplingMode: .greedy, maximumResponseTokens: PageAnswer.maxResponseTokens(for: model.contextSize))
        ))
        print("✓ Live FoundationModels paraphrase & grounding tests (contextSize=\(model.contextSize), overheadTokens=\(overhead))")
    }
}
