import Foundation

// Build a sparse logistic regression model from synthetic examples. Never read browser data.
@main struct TrainSearch {
    static func main() throws {
        let lines = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
        let extra = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8)
        let baseGroups = vocabulary(context: false)
        let contextGroups = vocabulary(context: true)

        let base = examples(lines, context: false)
        // Give the smaller corpus of contextual requests more influence.
        // Selected by cross-validation on training queries.
        let extended = examples(lines, context: true) + examples(extra, context: true, weight: 1.6)

        func fit(excluding fold: UInt64? = nil) -> (Weights, Weights) {
            let general = train(base.filter { $0.id % 5 != fold }, groups: baseGroups, cutoff: 11)
            let rows = extended.filter { $0.id % 5 != fold }
            let common = train(rows, groups: contextGroups, cutoff: 8)
            // Let a second fit explain some of each request with rare features.
            // They absorb idiosyncratic wording without growing the shipped tables.
            let detailed = train(rows, groups: contextGroups, cutoff: 8, includeRare: true)
            var context = Weights()
            for key in Set(common.keys).union(detailed.keys) {
                let sum = 3 * Int(common[key, default: 0]) + Int(detailed[key, default: 0])
                let combined = Int16((Double(sum) / 4).rounded())
                if combined != 0 { context[key] = combined }
            }
            return (general, context)
        }

        if CommandLine.arguments.contains("--cross-validate") {
            // Assign each query to one fold, independent of input order or label.
            // Opening words count twice only in the context model.
            let generalExamples = base + examples(extra, context: false)
            var correct = 0, longCorrect = 0, longCount = 0
            for fold: UInt64 in 0..<5 {
                let (model, contextual) = fit(excluding: fold)
                for (general, example) in zip(generalExamples, extended) where example.id % 5 == fold {
                    let long = example.keys.contains(SearchIntent.longID(SearchIntent.intercept))
                    let baseScore = general.keys.reduce(0) { $0 + Int(model[$1, default: 0]) }
                    let contextScore = example.keys.reduce(0) { $0 + Int(contextual[$1, default: 0]) }
                    let prediction = SearchIntent.classify(base: baseScore, context: contextScore, long: long)
                    let match = prediction == (example.label == 1)
                    if match { correct += 1 }
                    if long {
                        longCount += 1
                        if match { longCorrect += 1 }
                    }
                }
            }
            let percent = String(format: "%.2f", 100 * Double(correct) / Double(extended.count))
            print("Five-fold cross-validation: \(correct)/\(extended.count) correct (\(percent)%)")
            if longCount > 0 {
                let percentage = String(format: "%.2f", 100 * Double(longCorrect) / Double(longCount))
                print("Long searches: \(longCorrect)/\(longCount) correct (\(percentage)%)")
            }
            return
        }

        let (model, contextual) = fit()
        // Share one slot lookup. The extra score is used only for long
        // requests, so its long adjustment is always folded in at export.
        let keys = model.keys.lazy.map { $0 & SearchIntent.featureMask }
        let features = Set(keys).union(contextual.keys.lazy.map { $0 & SearchIntent.featureMask }).sorted()
        let entries = Dictionary(uniqueKeysWithValues: features.map { key -> (UInt64, UInt64) in
            let base = Int(model[key, default: 0])
            let adjusted = base + Int(model[SearchIntent.longID(key), default: 0])
            let entry = (key & SearchIntent.fingerprintMask) << 24
                | (UInt64(truncatingIfNeeded: adjusted) & 0xfff) << 12
                | (UInt64(truncatingIfNeeded: base) & 0xfff)
            precondition(SearchIntent.unpack(entry, long: false) == base &&
                         SearchIntent.unpack(entry, long: true) == adjusted, "Weight exceeds signed 12-bit range")
            return (key, entry)
        })
        // Start near 97% occupancy. The table need not round up to a power of two.
        var capacity = max(4, features.count + features.count / 32)
        for _ in 0..<10 {
            if let (multipliers, table) = place(features, entries: entries, capacity: capacity) {
                var contextWeights = [Int16](repeating: 0, count: capacity)
                for key in features {
                    let hash = SearchIntent.address(key)
                    let m = multipliers[SearchIntent.bucket(hash, count: multipliers.count)]
                    let slot = SearchIntent.slot(hash, multiplier: m, count: capacity)
                    precondition(table[slot] == entries[key])
                    contextWeights[slot] = contextual[key, default: 0] +
                        contextual[SearchIntent.longID(key), default: 0]
                }
                print("extension SearchIntent {")
                print("static let multipliers: [UInt16] = \(multipliers)")
                print("static let weights: [UInt64] = [")
                for entry in table { print("\(entry),") }
                print("]")
                print("static let contextWeights: [Int16] = [")
                printRows(contextWeights)
                print("]")
                exportSpelling(lines + "\n" + extra)
                print("}")
                return
            }
            capacity += max(1, capacity / 20)
        }
        fatalError("Could not place all features after ten attempts")
    }

    static func printRows<T: FixedWidthInteger>(_ values: [T]) {
        for start in stride(from: 0, to: values.count, by: 16) {
            print(values[start..<min(values.count, start + 16)].map(String.init).joined(separator: ",") + ",")
        }
    }

    static func examples(_ lines: String, context: Bool, weight: Double = 1) -> [Example] {
        lines.split(whereSeparator: \.isNewline).map { line in
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            precondition(fields.count == 2 && ["ai", "web"].contains(fields[0]) && !fields[1].isEmpty)
            var keys = [UInt64]()
            SearchIntent.features(String(fields[1]), context: context) { keys.append($0) }
            return Example(keys: keys, label: fields[0] == "ai" ? 1 : 0,
                           id: SearchIntent.wordID(fields[1]), weight: weight)
        }
    }

    static func vocabulary(context: Bool) -> [UInt64: UInt64] {
        // Pool evidence for sparse vocabulary. Expand the shared weights back
        // into the table at export so inference needs no vocabulary lookup.
        var groups = [UInt64: UInt64]()
        // A separate training-only feature lets each token learn a
        // correction to its group weight. Only their sum is exported.
        func share(_ keys: [UInt64]) {
            let group = keys[0] | (1 << 63)
            for key in keys {
                precondition(groups.updateValue(group, forKey: key) == nil, "Repeated pool entry")
            }
        }

        func pool(_ words: String, initial: Bool = false, numeric: Bool = false) {
            func feature(_ word: Substring) -> UInt64 {
                let token = SearchIntent.wordID(word) & SearchIntent.featureMask
                if numeric { return SearchIntent.numericID(token) }
                return initial ? SearchIntent.initialID(token) : token
            }
            share(words.split(whereSeparator: \.isWhitespace).map(feature))
        }

        func phrases(_ pairs: String...) {
            share(pairs.map { phrase in
                let words = phrase.split(separator: " ")
                precondition(words.count == 2, "Expected a pair of words")
                let pair = SearchIntent.pairID(SearchIntent.wordID(words[0]), SearchIntent.wordID(words[1]))
                return pair & SearchIntent.featureMask
            })
        }

        pool("""
            write draft compose eli5 tldr explainlikeimfive rewrite rephrase paraphrase proofread
            shorten summarize summarise simplify translate generate brainstorm outline suggest
            recommend craft design create invent describe teach explain elaborate illustrate clarify
            debug troubleshoot diagnose solve derive calculate analyze analyse evaluate critique
            review optimize refactor implement simulate compute estimate convert quiz rank
            breakdown imagine pitch name weigh persuade extract diagram
            reframe polish reword formalize adapt transform sketch scale divide split
            organize organise construct list arrange argue justify walk
            """, initial: true)
        pool("could would should", initial: true)
        pool("vs versus")
        pool("""
            breakup gift packing meal workout training study prep project budget travel
            savings practice lesson trip exercise dinner lunch
            """)
        pool("""
            mechanism mechanisms theory concept impact effect effects interaction relationship
            phenomenon paradox principle principles process processes behavior
            """)
        pool("""
            adapting handling coping dealing navigating balancing overcoming choosing resolving
            managing asking organizing getting negotiating deciding taking improving preparing
            """)
        pool("""
            awkward conflict boundaries struggling nervous stress overwhelmed anxious burnout
            uncomfortable losing motivation procrastination difficult
            """)
        pool("""
            welcome thankyou followup reminder cancellation abstract proposal introduction
            opener nudge response decline announcement pitch talking agenda
            """)
        pool("""
            missing inconsistent rejected ignored blank duplicate denied breaks freezing
            unresponsive delayed lag lagging disappeared unexpected clipped blocked
            """)
        pool("recipe recipes printable maker tools app plugin software")
        pool("""
            percentage proportion fraction estimated variance deviation median growth compound payment margin profit
            probability odds gross principal breakeven
            """)
        pool("since while even though despite only after during whenever already")
        pool("club series pilot finale dub dlc patch remake trophy cheats")
        pool("width length speed depth weight distance elevation author inventor")
        pool("urgent wash cleaners salon cleaning notary express services service center auto")
        pool("gaming office wireless wired portable frame jacket boots dress purifier headphones")
        pool("standard benchmark benchmarks sheet usage parameters")

        pool("how why what whats")
        pool("is are does do can will", initial: true)
        pool("if unless assuming suppose given provided considering")
        pool("roughly approximately equivalent equals equal divided multiplied minus plus times")
        pool("checker converter generator calculator decoder encoder tester viewer validator picker")
        pool("highlights replay playoffs recap fixtures kickoff lineup roster matchup")
        pool("spec pinout datasheet default syntax status codes changelog firmware")
        pool("size sizes black white blue green red grey gray brown beige charcoal navy pink yellow")
        pool("mens womens kids wide leather cotton linen stainless wool wooden waterproof insulated")
        pool("warranty refund returns return policy membership eligibility")
        pool("""
            tradeoffs tradeoff advantages disadvantages benefits drawbacks implications consequences
            causes alternatives
            """)
        pool("""
            explained explanation intuition reasoning intuitive intuitively analogy analogies
            eli5 nutshell rationale reason metaphor visualize visually
            """)
        pool("example examples scenario scenarios illustration walkthrough")
        pool("regex regexp snippet snippets pseudocode liner function formula script macro")
        pool("""
            download downloads login signin signup homepage website docs documentation manual
            manuals pdf wiki wikipedia reddit youtube github stackoverflow imdb tickets coupon
            coupons promo discount ebay amazon walmart
            """)
        pool("""
            lyrics chords ukulele tab tabs trailer netflix streaming movie film cast episode
            soundtrack song album vinyl mp3 karaoke remix
            """)
        pool("nearby nearest closest hours directions address zipcode")
        pool("""
            weather forecast temperature scores standings schedule stock price prices rates news
            headlines today tonight tomorrow current latest live
            """)
        pool("""
            crashing freezes hangs stuck randomly fails failing broken stopped keeps unable
            stutters stalls crashes dying dies drains flickers slows drops
            disconnects squeaks buzzing rattles shakes overheats restarting
            """)
        pool("i im ive my me mine we our us")
        pool("you your yours")
        pool("would could should might")
        pool("always sometimes often usually really actually suddenly")
        pool("""
            itinerary routine roadmap checklist ideas suggestions prompts tips strategies advice
            recommendations
            """)
        pool("poem haiku sonnet limerick joke story essay paragraph speech toast slogan tagline caption")
        pool("rewrite paraphrase summarize summarise reword rephrase shorten simplify proofread")
        pool("""
            won isn aren shouldn wouldn couldn didn don doesn wont isnt arent wouldnt shouldnt
            couldnt didnt dont doesnt
            """)
        pool("not never without instead")
        pool("buy sale purchase rental rentals shipping refurbished deals cheap cheapest outlet store shop")
        pool("official support contact helpdesk customer phone hotline tracking tracker")
        pool("""
            release date dates calendar deadline holidays results rankings population age height net
            worth capital
            """)
        pool("map maps location locations downtown airport parking menu reservation reservations delivery")
        pool("meaning definition synonym synonyms pronunciation spelling dictionary etymology origin")
        pool("""
            tutorial cheatsheet reference guide instructions specification specifications specs
            requirements compatibility
            """)
        pool("video videos podcast episodes playlist songs stream concerts concert channel season")
        pool("reviews ratings rating forum forums discussion threads")
        pool("difference differences comparison compare contrast")
        pool("page link portal directory lookup site archive database locator catalog listings find search")
        pool("where when who whose", initial: true)
        pool("monday tuesday wednesday thursday friday saturday sunday weekend morning evening afternoon")
        pool("january february march april may june july august september october november december")
        pool("""
            shops stores hotels hotel apartments flights restaurants restaurant cafe cafes clinic
            pharmacy dentist grocery groceries bakery gym library
            """)
        pool("open closed closes opens opening closing availability available")
        pool("debug troubleshoot diagnose optimize refactor fix repair resolve prevent avoid handle")
        pool("""
            email message reply apology invite invitation letter bio resume cover note thank
            congratulations birthday wedding farewell
            """)
        pool("better best worse worst pros cons between")
        pool("explain describe teach illustrate clarify demystify explainlikeimfive exemplify")
        pool("""
            design create build invent craft generate suggest brainstorm recommend propose plan
            draft compose write
            """)
        pool("""
            convince persuade respond negotiate politely gently friendly professional funny creative
            catchy concise shorter formal casual tone
            """)
        pool("failure issue error problem bug crash errors slow leaking flickering overheating disconnecting")
        pool("from by at in on near around")
        pool("how why what whats", initial: true)
        pool("i im ive my we our", initial: true)

        pool("audiobook audiobooks audible book paperback hardcover isbn novel authoring publisher")
        pool("spare accessory accessories replacement parts replacements attachment adapter filter cartridge kit")
        pool("luggage suitcase carryon backpack bag shoes shoe sneakers sneaker pants socks gloves shirt shirts")
        pool("places place brunch bar bars sushi pizza ramen diner bbq patio grill lounge")
        pool("""
            formats format options flag flags command option constants methods arguments properties api
            parameter schema
            """)
        pool("boiling melting atomic half isotope symbol mass constant density diameter radius coordinates")
        pool("""
            mm inches inch cm meters feet kilograms kg ounces miles mph fahrenheit celsius centimeters
            grams lb lbs
            """)
        pool("""
            depot ikea uniqlo costco bestbuy samsung apple sony nintendo lg nikon lenovo canon microsoft
            dell dyson
            """)
        pool("festival billboard top hits tour radio mix track tracks artist discography")
        pool("difficulty trouble frustrated scared worried procrastinating focus concentrating tackle")
        pool("worthwhile decide decision decisions prioritize priorities downsides considerations")
        pool("stale invalid refused mismatch permission unrecognized undefined null empty failed")
        pool("frequent noisy unstable flicker dropped bouncing flapping leak intermittent")
        pool("bright warm light soft extra slim fit xl large small medium high smart ultra pro max")
        pool("""
            alarm sensor motor driver charger cordless tool cable power battery monitor hub dock
            controller keyboard
            """)
        pool("""
            proportions combination combinations ratio scaled scaling amount yield serves portions
            servings sqft
            """)
        pool("""
            propagation absorption diffusion scattering evaporation erosion friction gravity entropy
            acceleration decay
            condensation convection vaporization capillary osmosis refraction conduction
            inertia buoyancy viscosity cavitation leidenfrost radiation sublimation diffraction
            """)
        pool("""
            becoming maintaining avoiding reducing changing preventing stopping working planning
            understanding finding building making keeping
            """)
        pool("steps breakdown approach strategy solution solutions approaches habits structure framework")
        pool("else still just now ever more most too much many")
        pool("first last next second third fourth")
        pool("takes makes uses works know happens happen affect affects change changes differ mean behaves")

        pool("fax toll helpline telephone billing claims department")
        pool("""
            application registration register renewal renew license fee fees form forms permit permits
            certificate
            """)
        pool("""
            source sources original transcript primary quote citation citations article articles reports
            publication paper published journal
            """)
        pool("""
            financial investor earnings quarter quarterly shareholder share ticker dividend market
            historical history statistics stats
            """)
        pool("hiring salary jobs careers employment internship openings vacancies pay wages")
        pool("online local zip postal county neighborhood town district street ave")
        pool("""
            nyc ny ca sf co los angeles seattle boston chicago austin denver portland francisco dallas
            london miami brooklyn
            """)
        pool("train bus route routes transit subway departures terminal arrivals trains flight airline")
        pool("promotional promotion clearance deal bargains affordable")
        pool("policies rules laws law legal regulations regulation allowed limits limit restrictions required")
        pool("outage outages down detector currently yesterday past recent newest upcoming announced")
        pool("locate ordering pickup rent booking reserve")
        pool("model serial part item edition version sku gen generation pack bundle set genuine oem")
        pool("guides handbook cheat sample templates free")
        pool("""
            simplest efficient effective easiest optimal safe safer fastest reliable practical ideal
            preferable realistic good
            """)
        pool("weighing choose pick prefer consider determine debating torn")
        pool("way ways method technique techniques trick tricks")
        pool("produce make come devise prepare turn")
        pool("sentence wording text description headline title titles summary request complaint")
        pool("""
            informal direct polite softer nicer kindly clearer natural harsh blunt assertive firm upbeat
            elegant
            """)
        pool("""
            coworker boss manager teammate colleague friend partner parents parent roommate landlord
            neighbor client team family kid
            """)
        pool("chances likelihood likely expected hypothetical hypothetically")
        pool("tried anymore seems gone wrong refuses stops frozen fine properly")
        pool("few fewer enough need trying wondering curious understand figure thinking")
        pool("confused confusing upset anxiety fear guilt afraid stressed")

        pool("fantasy fictional fiction worldbuilding dnd rpg plot premise backstory hook quest villain character")
        pool("tailor locksmith cobbler alterations florist plumber barber handyman")
        pool("spinner hardshell duffel satchel trolley stroller")
        pool("deadlock race concurrency concurrent locking contention starvation consistency atomicity latency")
        pool("react vue redux swiftui kotlin typescript nodejs django flask rust postgres kubernetes")
        pool("faults malfunction glitches glitch dead interrupted")
        pool("risk risks downside merits compromise weaknesses strengths pitfalls")
        pool("renovation replacing upgrading rewiring installing switching rebuilding renting adding")
        pool("national federal municipal public council board commission bureau agency")
        pool("compliance filing statute ordinance act licensing registry")
        pool("clip documentary livestream recording")
        pool("dmv bmv irs tsa usps usda nih fda fcc sec visa medicare immigration ssa")
        pool("revenue fiscal outlook guidance")
        pool("derivative integral calculus differentiate integrate algebra subtraction division multiplication equation theorem")

        pool("""
            statement statements circular notice notices notification advisory advisories
            announcements press newsroom
            """)
        pool("reported issued posted released updated listed scheduled confirmed approved proposed")
        pool("confirm verify check retrieve visit obtain browse fetch view")
        pool("""
            closures cancel cancelled canceled cancellations delays disruption disruptions suspended
            suspension rescheduled
            """)
        pool("postponed extended declared lifted expire expires reopened")
        pool("""
            applicable permitted accepted valid prohibited requires mandatory qualify eligible
            exempt authorization exemption qualifications
            """)
        pool("""
            canada california washington texas florida oregon ohio arizona wisconsin illinois
            massachusetts colorado michigan jersey virginia minnesota
            """)
        pool("nj il wa orlando philadelphia phoenix san diego houston toronto paris sydney")
        pool("""
            city authority administration ministry court supreme senate legislature parliament
            congress governor mayor treasury
            """)
        pool("""
            bank central exchange indexes index bond bonds currency shares futures stocks securities
            trading nasdaq inflation funds investors fund
            """)
        pool("realtime updates radar alerts alert")
        pool("tuition dues taxes")
        pool("timetable timetables station departure arrival ferry shuttle rail gate fare airfare")
        pool("museum venue arena stadium theatre theater zoo university hospital school campus resort")
        pool("account apply ticket admission passes bookings appointments appointment")
        pool("archives records coverage vacancy inventory")
        pool("report data dataset census figures survey")
        pool("doc documents document")
        pool("playing footage photograph photos pictures clips broadcast")
        pool("install installer")
        pool("utility finder grader translator")
        pool("offers specials discounts")
        pool("formulate outline imagine construct")
        pool("condense improve critique revise edit polish convert translate compress")
        pool("communicate say ask tell initiate confront apologize")
        pool("evaluate weigh balance assess select comparing")
        pool("""
            derive calculate estimate compute solve divide split distribute allocate simulate
            approximate factor
            """)
        pool("logic dynamics physics science analysis cause")
        pool("easier simpler safest reasonable smarter")
        pool("worry concern exhausted loneliness")
        pool("constantly spinning glitchy")
        pool("corrupt failures symptoms warning warnings")
        pool("uneven strange blurry weird loud unusual weak")
        pool("dialogue setting ending scene monologue arc")
        pool("respectful diplomatic honest humorous compelling")
        pool("objectives priority situation choice dilemma constraints goals goal")

        pool("cheaper pricier costlier quieter bigger smaller faster slower longer closer farther")
        pool("eeoc ftc cfpb uspto fema uscis hhs epa usgs noaa nps")
        pool("reuters bloomberg associated npr bbc cnn cnbc wsj")
        pool("covering mentioning highlighting explaining reminding inviting thanking welcoming announcing")
        pool("newsletter flyer blurb handout bulletin poster update")
        pool("chance unlikely uncertainty uncertain")
        pool("refinance refinancing paying payback prepay prepaid")
        pool("exercises stretches stretch warmup warmups drills mobility stretching")
        pool("adoptable adopt adoption listing classifieds")
        pool("teaching learning visualization visualizing")

        phrases("manual for", "official documentation", "documentation for", "official guide", "user manual",
                "service manual", "reference for", "manual section", "official docs", "datasheet for",
                "instructions for", "installation guide")
        phrases("looking for", "search for", "where can", "where do", "find the", "which stores", "in stock",
                "for sale", "near me", "places to")
        phrases("can you", "could you", "will you", "would you")
        phrases("actual photos", "a video", "youtube video", "pictures of", "photos of", "clip of",
                "video showing", "video of", "a clip", "on youtube", "on reddit", "a tutorial",
                "reddit thread", "the original", "the official")
        phrases("current price", "ticket prices", "opening hours", "right now", "this weekend", "today near",
                "this week", "schedule for", "tickets for", "available in", "release date", "the latest",
                "upcoming events")
        phrases("link to", "the link", "can find", "the website", "official site", "website for",
                "status of", "official website", "official page", "download the", "sign up", "where is")
        phrases("rules for", "policy for", "terms and", "deadline for", "according to", "requirements for",
                "rates for", "notice of", "list of", "public records")
        phrases("i do", "to do", "to get", "to make", "to say", "i make", "i tell", "i change", "i fix",
                "to fix", "to handle", "to keep", "to take")
        phrases("the difference", "pros and", "and cons", "the pros", "trade offs", "compare the", "or just",
                "vs buying", "better for", "better than")
        phrases("go wrong", "keeps getting", "working after", "my computer", "my laptop", "my phone",
                "my app", "my code", "my car", "my dog")
        phrases("per person", "a month", "per month", "a day", "per day", "a week", "each day", "every day",
                "a year", "per year", "a minute", "an hour")
        phrases("without using", "without having", "without losing", "without making", "while keeping",
                "without changing", "without sounding")
        phrases("of my", "with my", "on my", "for my", "by my", "to my", "in my", "at my", "about my",
                "from my")
        phrases("come up", "write a", "draft a", "make a", "give a", "suggest a", "generate a", "outline a",
                "design a", "create a", "plan a", "need a", "explain the", "explain why", "explain how",
                "explain it")
        phrases("step by", "by step", "plain english", "simple terms", "for beginners", "for kids",
                "simple example", "like im", "in simple")
        phrases("an email", "a letter", "a message", "a response", "a text", "a reply", "a note", "a short",
                "this into", "make it", "me write", "me come", "ideas for")
        phrases("the cause", "what causes", "what makes", "is happening", "what went", "can cause",
                "most likely", "could be", "might be", "i check", "to check")
        phrases("i am", "i cant", "i dont", "i cannot", "i always", "i feel", "i was", "my first", "we are",
                "we re")

        if context {
            pool("""
                sports nba nhl mlb nfl uefa ncaa nflpa epl fifa fiba wnba olympics nascar pga afc espn statcast
                atp wta playoff finals league championship champion
                """)
            pool("""
                osha cpsc nhtsa acs hud eia doi ncbi gov ecb bls bea fao usace usaid dol cms faa dot usfs nsf
                va hmrc
                """)
            pool("""
                mdn rfc manpage developer javadoc manpages changelogs repo repositories releases howto sdk
                dockerhub npm pypi
                """)
            pool("""
                dimensions measurements capacity torque wattage voltage amperage spacing minimum maximum
                recommended threshold rated tolerance
                """)
            pool("""
                macos ios macbook iphone android surface ipad galaxy macbooks thinkpad airpods playstation xbox
                nvidia asus zotac logitech roku fitbit pixel
                """)
            pool("""
                honda toyota kia chevy chevrolet nissan tesla subaru ford gm mazda sienna hyundai camry prius
                audi volkswagen bmw
                """)
            pool("""
                whirlpool bosch frigidaire ge panasonic ryobi kenmore breville kitchenaid craftsman makita
                dewalt ninja philips milwaukee maytag miele electrolux
                """)
            pool("""
                pension retirement grants allowance payouts benefit subsidy deduction credits deductions rebate
                contribution withholding bracket
                """)
            pool("""
                enrollment acceptance admissions guidelines criteria cutoff waiver rule qualification timeline
                procedure deadlines
                """)
            pool("routing number addresses code postcode tollfree centers")
            pool("""
                penalty penalties liability violations violation restriction prohibitions enforcement exception
                requirement
                """)
            pool("""
                arxiv pubmed jama jstor ieee lancet scienceopen scopus research bibliography meta peer trial
                randomized controlled clinical
                """)
            pool("""
                viewing screenshot screenshots vimeo hulu disney watch tiktok spotify itunes discogs soundcloud
                """)
            pool("coach credited played composer actor starring actress singer featuring narrator")
            pool("""
                cleveland madison nashville pittsburgh minneapolis charlotte york newark savannah atlanta
                baltimore vegas richmond columbus indianapolis cincinnati memphis
                """)
            pool("""
                kansas louisiana tennessee indiana maryland maine montana connecticut idaho alaska missouri
                alabama iowa wyoming dakota nevada carolina arkansas utah delaware vermont mississippi ontario
                alberta scotland wales england
                """)
            pool("ga az mn md sc tn fl tx nc wi pa oh ma mi")
            pool("delta amtrak united southwest airways airlines baggage checkin ryanair")
            pool("""
                holdings portfolio dividends etf etfs equity brokerage prospectus vanguard fidelity schwab
                """)
            pool("pricing rollout subscriptions subscription tariffs quota tier plans charges cost")
            pool("compatible recall authorized fitment supplier order")
            pool("state township government departments")
            pool("repository patent table")
            pool("""
                praising commending acknowledging recognizing congratulating addressing conveying expressing
                """)
            pool("""
                aftertaste bitter watery chalky tough mushy soggy burnt bland sour rubbery gummy gritty lumpy
                grainy curdled undercooked flavor
                """)
            pool("outweigh drawback evaluating")
            pool("self publishing pitching outsourcing insourcing contracting financing renovating")
            pool("workbook pivot rows subtotal totals sum sumif sumifs column columns averages cells")
            pool("showing graph chart graphing scatterplot plots diagram")
            pool("""
                emphasize highlight acknowledge phrasing balanced praise encourage constructive tactfully
                calmly compliment
                """)
            pool("mystery hazard hazardous underlying significance importance safety")
            pool("adjustments tweaks configurations factors practices")
            pool("scripts feedback comments reviewing coaching roleplay")
            pool("upfront longterm preferences")
            pool("implement transform mock")
            pool("manageable lowcost useful")
            phrases("intro script", "podcast intro", "opening monologue", "short script", "video script",
                    "voice over", "speech for", "opening line", "opening paragraph", "closing paragraph",
                    "reply to", "script for", "dialogue between", "email to", "message to", "letter to",
                    "a script", "script about", "speech about")
            phrases("tends to", "reason behind", "mechanism behind", "physics behind", "math behind",
                    "explanation of", "effect of", "impact of", "explained through", "analogy for")
            phrases("have to", "need to", "eligible for", "qualify for", "allowed to", "permitted to",
                    "required for", "requirements to", "policy on", "rules on")
            phrases("price of", "cost of", "cost to", "times for", "fee for", "hours for", "schedule of",
                    "when does", "when do", "is there", "what time")
            phrases("changing the", "help me", "way to", "ways to", "best way", "easiest way", "ideas to",
                    "worth it", "pros cons", "instead of", "rather than", "how should", "how would")
            phrases("with no", "but not", "even after", "only after", "only when", "even though",
                    "but still", "what could", "figure out", "what might")
        }

        // Pool the long-query corrections independently from the base weights.
        for (key, group) in groups {
            precondition(groups.updateValue(SearchIntent.longID(group),
                                            forKey: SearchIntent.longID(key)) == nil)
        }

        // In a numeric query, pool reasoning and lookup signals separately.
        pool("if assuming given suppose when whether enough worth should would could", numeric: true)
        pool("per each every total remaining left average rate percent interest split ratio times", numeric: true)
        pool("calculate compute estimate solve evaluate compare convert explain plan write generate", numeric: true)
        pool("hours hour minutes minute seconds days weeks months years miles meters grams watts", numeric: true)
        pool("price prices under cost buy sale deals reviews specs discount coupon near nearby", numeric: true)
        pool("model series version generation edition season episode release update download manual", numeric: true)
        pool("error fails crashes failing stuck exits broken after keeps stopped", numeric: true)
        pool("plus minus divided multiplied equals equivalent equal roughly approximately", numeric: true)
        pool("spec default pinout datasheet diagram reference pdf docs status", numeric: true)
        pool("how why what whats", numeric: true)

        return groups
    }

    // Keep known spellings, including rare words that should never be
    // rewritten as more common neighbors. Cap counts to fit in seven bits.
    static func exportSpelling(_ lines: String) {
        var counts = [UInt64: Int]()
        for row in lines.split(whereSeparator: \.isNewline) {
            let query = row.split(separator: "\t")[1].lowercased()
            for word in query.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
                guard (3...20).contains(word.utf8.count),
                      word.utf8.allSatisfy({ (97...122).contains($0) }) else { continue }
                counts[SearchIntent.wordID(word), default: 0] += 1
            }
        }
        var size = 1
        while size * 7 < counts.count * 10 { size *= 2 }
        var slots = [UInt32](repeating: 0, count: size)
        for id in counts.keys.sorted() {
            var i = Int(truncatingIfNeeded: id) & (size - 1)
            let tag = SearchIntent.spellingTag(id)
            while slots[i] != 0 {
                precondition(slots[i] & ~127 != tag, "Spelling table fingerprint collision")
                i = (i + 1) & (size - 1)
            }
            slots[i] = tag | UInt32(min(127, counts[id]!))
        }
        print("static let spellings: [UInt32] = [")
        printRows(slots)
        print("]")
    }

    struct Example {
        let keys: [UInt64]
        let label: Double
        let id: UInt64
        let weight: Double
    }

    typealias Weights = [UInt64: Int16]

    static func train(_ examples: [Example], groups: [UInt64: UInt64], cutoff: Int16,
                      includeRare: Bool = false) -> Weights {
        var counts = [UInt64: Int]()
        let samples = examples.map { row in
            let features = row.keys + row.keys.compactMap { groups[$0] }
            for key in features { counts[key, default: 0] += 1 }
            return (features, row.label, row.weight)
        }
        // Index features once. Scale each update by feature frequency so
        // common terms and the intercept stay stable as the corpus grows.
        let keys = counts.keys.filter { includeRare || counts[$0]! >= 2 }.sorted()
        let penalty = includeRare ? 0.03 : 0.28
        let index = Dictionary(uniqueKeysWithValues: keys.enumerated().map { ($1, $0) })
        let rows = samples.map { features, label, weight in
            (features.compactMap { index[$0] }, label, weight)
        }
        let steps = keys.map { 0.5 / (Double(counts[$0]!) + 1) }
        var weights = [Double](repeating: 0, count: keys.count)
        for _ in 0..<160 {
            var gradient = weights.map { -penalty * $0 }
            for (indices, label, weight) in rows {
                let score = indices.reduce(0.0) { $0 + weights[$1] }
                let error = (label - 1 / (1 + exp(-score))) * weight
                for i in indices { gradient[i] += error }
            }
            for i in keys.indices { weights[i] += steps[i] * gradient[i] }
        }
        // Drop weak coefficients before sizing the table.
        let vocabulary = Set(keys.filter { counts[$0]! >= 2 }).subtracting(groups.values).union(groups.keys).sorted()
        return Dictionary(uniqueKeysWithValues: vocabulary.compactMap { key -> (UInt64, Int16)? in
            let shared = groups[key].flatMap { index[$0] }.map { weights[$0] } ?? 0
            let weight = shared + (index[key].map { weights[$0] } ?? 0)
            let quantized = Int16((weight * 100).rounded())
            guard abs(quantized) >= cutoff else { return nil }
            return (key, quantized)
        })
    }

    // Place larger buckets first while most slots are still free. If a
    // bucket cannot be placed, retry the whole table at the next size.
    static func place(_ keys: [UInt64], entries: [UInt64: UInt64], capacity: Int) -> ([UInt16], [UInt64])? {
        var table = [UInt64](repeating: 0, count: capacity)
        var bucketCount = 1
        while bucketCount * 4 < entries.count { bucketCount *= 2 }
        var multipliers = [UInt16](repeating: 0, count: bucketCount)
        let buckets = Dictionary(grouping: keys) {
            SearchIntent.bucket(SearchIntent.address($0), count: multipliers.count)
        }
        let ordered = buckets.sorted {
            if $0.value.count == $1.value.count { return $0.key < $1.key }
            return $0.value.count > $1.value.count
        }
        for (bucket, values) in ordered {
            let hashes = values.map { SearchIntent.address($0) }
            for m in stride(from: UInt16(1), through: UInt16.max, by: 2) {
                let slots = hashes.map { SearchIntent.slot($0, multiplier: m, count: capacity) }
                guard slots.allSatisfy({ table[$0] == 0 }), Set(slots).count == slots.count else { continue }
                multipliers[bucket] = m
                for (slot, value) in zip(slots, values) { table[slot] = entries[value]! }
                break
            }
            guard multipliers[bucket] != 0 else { return nil }
        }
        return (multipliers, table)
    }
}
