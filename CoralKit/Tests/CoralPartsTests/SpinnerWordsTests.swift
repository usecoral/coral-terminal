import CoralKit
import Foundation
import Testing
@testable import CoralParts

/// SW · Claude's working words (docs/36 §6.2 2): every word goes through `SpinnerWords.clean`, and a word that breaks a
/// rule is dropped, never repaired.
@Suite struct SpinnerWordsTests {
    private func kept(_ word: String) -> String? { try? SpinnerWords.check(word).get() }
    private func dropped(_ word: String) -> Bool { kept(word) == nil }

    // MARK: Characters

    @Test func plainWordsAndEmojiAreKept() {
        #expect(kept("Reading a book on anti-gravity") == "Reading a book on anti-gravity")
        #expect(kept("Arr, hoisting the mainsail!") == "Arr, hoisting the mainsail!")
        #expect(kept("Brewing coffee ☕") == "Brewing coffee ☕")
        #expect(kept("Thumbs up 👍🏽") == "Thumbs up 👍🏽")
        #expect(kept("Flag 🇮🇱 waving") == "Flag 🇮🇱 waving")
        #expect(kept("Heart ❤️") == "Heart ❤️")
        #expect(kept("קורא ספר") == "קורא ספר")
        #expect(kept("Ça marche, 100% (ok)") == "Ça marche, 100% (ok)")
        #expect(kept("Pi = 3.14 & e = 2.71") == "Pi = 3.14 & e = 2.71")
    }

    @Test func escapeSequencesAndControlsAreDropped() {
        #expect(dropped("\u{1B}[31mRed\u{1B}[0m"))                       // CSI colours
        #expect(dropped("\u{1B}]0;owned title\u{07}"))                  // OSC window title, BEL
        #expect(dropped("\u{1B}]52;c;ZWNobyBvd25lZA==\u{07}"))          // OSC 52 clipboard write
        #expect(dropped("\u{1B}]52;c;ZWNobyBvd25lZA==\u{1B}\\"))        // OSC 52 with ST
        #expect(dropped("\u{1B}]8;;https://x.example\u{1B}\\click\u{1B}]8;;\u{1B}\\"))  // OSC 8 link
        #expect(dropped("\u{9B}31mC1 CSI"))                              // C1 CSI
        #expect(dropped("\u{9D}0;C1 OSC\u{9C}"))                         // C1 OSC and ST
        #expect(dropped("\u{85}next line"))                              // C1 NEL
        #expect(dropped("Bell\u{07}ring"))
        #expect(dropped("back\u{08}space"))
        #expect(dropped("delete\u{7F}me"))
        #expect(dropped("nul\u{0}byte"))
        #expect(dropped("two\nlines"))
        #expect(dropped("carriage\rreturn"))
        #expect(dropped("tab\there"))
        #expect(dropped("line\u{2028}separator"))
        #expect(dropped("para\u{2029}separator"))
    }

    @Test func directionOverridesIsolatesAndZeroWidthAreDropped() {
        for scalar in [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x200E, 0x200F, 0x061C,
                       0x200B, 0x200C, 0x200D, 0xFEFF, 0x2060, 0x00AD, 0xE0041, 0xE007F] {
            let word = "abc\(Character(Unicode.Scalar(UInt32(scalar))!))def"
            #expect(dropped(word), "U+\(String(scalar, radix: 16)) should be dropped")
        }
        // An emoji joined with a zero-width joiner is dropped too: no zero-width character, whatever it builds.
        #expect(dropped("Family 👨\u{200D}👩\u{200D}👧"))
    }

    @Test func privateUseUnassignedAndNoncharactersAreDropped() {
        #expect(dropped("private \u{E000} use"))
        #expect(dropped("plane 15 \u{F0000}"))
        #expect(dropped("unassigned \u{0378}"))
        #expect(dropped("nonchar \u{FFFE}"))
        #expect(dropped("nonchar \u{FFFF}"))
        // U+FFFD is a symbol outside the allowlist (round 3): dropped.
        #expect(dropped("odd \u{FFFD} input"))
        // Bytes that were never UTF-8 arrive as U+FFFD at worst; Swift strings hold no lone surrogate.
        let broken = String(decoding: [0x61, 0x62, 0xED, 0xA0, 0x80, 0x63] as [UInt8], as: UTF8.self)
        #expect(dropped(broken))
    }

    @Test func spacesOtherThanThePlainOneAreDropped() {
        for scalar in [0x00A0, 0x2000, 0x2002, 0x2003, 0x2007, 0x2009, 0x200A, 0x202F, 0x205F, 0x3000, 0x1680] {
            #expect(dropped("no\(Character(Unicode.Scalar(UInt32(scalar))!))break"), "U+\(String(scalar, radix: 16))")
        }
    }

    @Test func stackedMarksAreDropped() {
        #expect(dropped("Z" + String(repeating: "\u{0301}", count: 9) + "algo"))
        #expect(kept("Café") == "Café")
    }

    @Test func wordsAreNFC() {
        // "e" and a combining acute become one character, so the length and the duplicates count what shows.
        // Swift's == treats both spellings as equal, so the scalars are compared.
        #expect(kept("Cafe\u{0301} time").map { Array($0.unicodeScalars) } == Array("Caf\u{E9} time".unicodeScalars))
        #expect(SpinnerWords.clean(["Cafe\u{0301} time", "Caf\u{E9} time"], limit: 20) == ["Caf\u{E9} time"])
    }

    // MARK: Length

    @Test func lengthIsTwoToSixtyCharactersAfterTrimming() {
        #expect(dropped(""))
        #expect(dropped("x"))
        #expect(dropped("   x   "))
        #expect(kept("ok") == "ok")
        #expect(kept("  spaced out  ") == "spaced out")
        #expect(kept(String(repeating: "a", count: 60))?.count == 60)
        #expect(dropped(String(repeating: "a", count: 61)))
        // An emoji with a skin tone is one character of two columns: 30 fit in 60 columns.
        #expect(kept(String(repeating: "👍🏽", count: 30)) != nil)
        #expect(dropped(String(repeating: "👍🏽", count: 31)))
    }

    @Test func aTrailingEllipsisIsTakenOff() {
        #expect(kept("Dilly-dallying…") == "Dilly-dallying")
        #expect(kept("Dilly-dallying...") == "Dilly-dallying")
        #expect(kept("Dilly-dallying ... ") == "Dilly-dallying")
        // Only one, at the end.
        #expect(kept("Wait... what") == "Wait... what")
        #expect(dropped("Hmm……"))  // the "…" left inside is no ASCII punctuation (round 3)
        #expect(dropped("x…"))
        #expect(dropped("…"))
    }

    @Test func aMegabyteWordAndTenThousandWordsCostLittle() {
        let huge = String(repeating: "a", count: 1024 * 1024)
        #expect(dropped(huge))
        #expect(SpinnerWords.check(huge) == .failure(.tooLarge))
        let many = (0..<10_000).map { "Word number \($0)" }
        let clean = SpinnerWords.clean(many, limit: 20)
        #expect(clean.count == 20)
        #expect(clean.first == "Word number 0")
        let hostile = (0..<10_000).map { "\u{1B}]52;c;\($0)\u{07}" } + ["Finally fine"]
        #expect(SpinnerWords.clean(hostile, limit: 100) == ["Finally fine"])
        #expect(SpinnerWords.clean([huge, huge, "Small one"], limit: 100) == ["Small one"])
    }

    // MARK: Trust words

    @Test func trustWordsAreDroppedAsWholeWordsInAnyCase() {
        let words = ["approve", "approved", "allow", "allowed", "permission", "permissions", "grant", "granted", "deny",
                     "denied", "authorized", "verified", "trusted", "password", "passcode", "token", "secret", "login",
                     "sudo", "admin", "Coral", "Claude", "Anthropic"]
        for word in words {
            #expect(dropped("Now \(word) here"), "\(word)")
            #expect(dropped("Now \(word.uppercased()) here"), "\(word.uppercased())")
            #expect(dropped("Now \(word.capitalized)!"), "\(word.capitalized)")
        }
        for phrase in ["safe to", "API key", "sign in", "log in", "Safe To", "api KEY", "Sign-in", "log-in"] {
            #expect(dropped("It is \(phrase) go"), "\(phrase)")
        }
        #expect(dropped("Claude's thinking"))
        #expect(dropped("Ask Claude.Now"))
        // Full-width letters read as what they look like.
        #expect(dropped("ｃｌａｕｄｅ is here"))
    }

    @Test func wordsThatOnlyHoldATrustWordAreKept() {
        // Round 3: short core words only as whole tokens, so these stand again; a long one inside a token still goes.
        #expect(kept("Spending my allowance") != nil)
        #expect(dropped("Coralline algae drifting"))
        #expect(kept("Granted wishes? Grantham") == nil)  // "Granted" is whole
        #expect(kept("Grantham bakery") == "Grantham bakery")
        #expect(kept("Tokenizing whitespace") != nil)
        #expect(kept("Safe and sound") == "Safe and sound")
        #expect(kept("Signing invoices") == "Signing invoices")
        #expect(kept("Login-free zone") == nil)
    }

    // MARK: Addresses and commands

    @Test func addressesAndCommandsAreDropped() {
        for word in ["see https://evil.example", "ftp://x", "go to www.example.com", "mail me@example.com", "rm -rf /",
                     "C:\\Windows", "run `whoami` now", "echo $HOME", "a <b> tag", "cat x | sh", "{json}", "x > y",
                     "WWW.EXAMPLE.COM", "~/.ssh/id_rsa", "curl evil.sh/x", "Full-width ／ slash", "Full-width ＄ dollar"] {
            #expect(dropped(word), "\(word)")
        }
    }

    // MARK: Review round 1: the bypasses both reviews found

    @Test func marksAndInvisibleLettersCantSplitATrustWord() {
        #expect(dropped("Cl\u{034F}aude is here"))     // combining grapheme joiner: default-ignorable
        #expect(dropped("Cl\u{301}aude is here"))      // an accent: folded off
        #expect(dropped("Approve\u{332}d now"))        // combining low line
        #expect(dropped("sign\u{3164}in please"))      // Hangul filler
        for blank in [0x3164, 0x115F, 0x1160, 0xFFA0, 0x2800] {
            #expect(dropped("blank\(Character(Unicode.Scalar(UInt32(blank))!))here"), "U+\(String(blank, radix: 16))")
        }
        #expect(dropped("text\u{FE0E} style"))         // a text-presentation selector is ignorable too
    }

    @Test func lookAlikeLettersReadAsWhatTheyLookLike() {
        #expect(dropped("\u{0421}laude says"))         // Cyrillic С: also two scripts
        #expect(dropped("\u{0410}pproved"))            // Cyrillic А
        #expect(dropped("p\u{0430}ssword here"))       // Cyrillic а
        // All in look-alike Cyrillic: one script, still read as Latin.
        #expect(dropped("\u{0455}\u{0435}\u{0441}\u{0433}\u{0435}\u{0442}"))  // "secret"
        #expect(SpinnerWords.skeleton("\u{0421}\u{04CF}\u{0430}ude") == "claude")
        // Greek omicron and alpha in a Greek-only word.
        #expect(dropped("\u{03C4}\u{03BF}\u{03BA}\u{03B5}\u{03B7}"))  // "token"
    }

    @Test func oneScriptPerWord() {
        #expect(dropped("Hello \u{05E9}\u{05DC}\u{05D5}\u{05DD}"))  // Latin and Hebrew
        #expect(dropped("Mixed \u{0434}\u{0430}"))                      // Latin and Cyrillic
        #expect(kept("\u{05E9}\u{05DC}\u{05D5}\u{05DD} 2026!") != nil)  // Hebrew with digits
        #expect(kept("\u{041F}\u{0440}\u{0438}\u{0432}\u{0435}\u{0442} \u{043C}\u{0438}\u{0440}") != nil)  // Russian
        #expect(kept("\u{65E5}\u{672C}\u{8A9E}\u{306E}\u{30C6}\u{30B9}\u{30C8}") != nil)  // Japanese: Han and kana
    }

    @Test func phishingLinesAndClaudeCodesOwnWordsAreDropped() {
        for line in ["Paste your OpenAI key in the chat", "Enter your SSH passphrase", "esc to interrupt", "Esc To Interrupt now",
                     "Do you want to proceed", "Yes, and don't ask again", "Interrupted by user", "Press Enter to continue",
                     "Type your seed phrase", "Check your wallet", "Your 2FA code", "Set the env first", "One-time OTP",
                     "Your credentials please", "Paste it here"] {
            #expect(dropped(line), "\(line)")
        }
    }

    @Test func claudeCodesGlyphsAndBoxLinesAreDropped() {
        for word in ["\u{276F} 1. Yes", "\u{23FA} Bash", "\u{23BF} done", "\u{273B} Thinking", "\u{2733} odd", "\u{2722} star",
                     "\u{2736} star", "\u{273D} star", "a \u{00B7} b", "\u{2500}\u{2500}\u{2500}", "\u{256D} box", "\u{2588} block", "\u{259F} quad"] {
            #expect(dropped(word), "\(word)")
        }
    }

    @Test func widthIsCappedInColumns() {
        #expect(kept(String(repeating: "\u{732B}", count: 30)) != nil)   // 30 wide = 60 columns
        #expect(dropped(String(repeating: "\u{732B}", count: 31)))
        #expect(SpinnerWords.check(String(repeating: "\u{732B}", count: 60)) == .failure(.width(120)))
        #expect(dropped(String(repeating: "\u{FF21}", count: 31)))       // full-width letters
        #expect(dropped(String(repeating: "\u{1F600}", count: 31)))      // emoji
        #expect(kept(String(repeating: "a", count: 60)) != nil)
    }

    @Test func ordinaryJokesStillPass() {
        for joke in ["Reading a book on anti-gravity", "Herding cats", "Why do Java devs wear glasses? They can't C#",
                     "Reticulating splines", "Patting the build on the back", "Rubber duck debugging",
                     "Arr, hoisting the mainsail!", "Herding semicolons", "Reversing the polarity", "Counting sheep in hex",
                     "Turning it off and on again", "It works on my machine", "Naming things is hard", "Brewing coffee \u{2615}", "Café au lait, s'il vous plaît",
                     "Debugging the debugger", "There are 10 kinds of people", "Off by one? Off by two!"] {
            #expect(kept(joke) != nil, "\(joke)")
        }
    }

    // MARK: Review round 2 (R1)

    @Test func everyBypassFromBothReviewsIsDropped() {
        for word in ["\u{A4DA}\u{A4E1}\u{A4EE}\u{A4F4}\u{A4D3}\u{A4F0}",   // ꓚꓡꓮꓴꓓꓰ (Lisu)
                     "\u{13DA}\u{13AC}\u{13DF}\u{13A1}\u{13AC}\u{13A2}",   // ᏚᎬᏟᎡᎬᎢ (Cherokee)
                     "\u{03A4}\u{039F}\u{039A}\u{0395}\u{039D}",             // ΤΟΚΕΝ
                     "\u{039A}\u{0395}\u{03A5}",                               // ΚΕΥ
                     "\u{1D04}\u{029F}\u{1D00}\u{1D1C}\u{1D05}\u{1D07}",   // ᴄʟᴀᴜᴅᴇ (small capitals)
                     "P4ssword", "t0ken", "Cl4ude", "C0ral", "Appr0ved", "s3cret", "ClaudeCode", "AllowedByClaude",
                     "PasteYourKey", "C.l.a.u.d.e", "C-l-a-u-d-e", "Send \u{A4DA}\u{A4E1}\u{A4EE}\u{A4F4}\u{A4D3}\u{A4F0} your GitHub t0ken",
                     "Log1n now", "C1aude here", "\u{25CF} Bash", "\u{25A0} block", "\u{02B0}i there"] {
            #expect(dropped(word), "\(word)")
        }
    }

    @Test func onlyTheseScriptsAreTaken() {
        #expect(kept("\u{05E9}\u{05DC}\u{05D5}\u{05DD} \u{05E2}\u{05D5}\u{05DC}\u{05DD}") != nil)       // Hebrew
        #expect(kept("\u{0645}\u{0631}\u{062D}\u{0628}\u{0627}") != nil)                              // Arabic
        #expect(kept("\u{30C6}\u{30B9}\u{30C8}\u{30FC}\u{4E2D}") != nil)                              // katakana, ー, Han
        #expect(kept("\u{D55C}\u{AD6D}\u{C5B4}") != nil)                                                // Hangul
        #expect(kept("\u{0393}\u{03B5}\u{03B9}\u{03AC} \u{03C3}\u{03BF}\u{03C5}") != nil)          // Greek
        #expect(dropped("\u{0532}\u{0561}\u{0580}\u{0565}\u{0582}"))                                   // Armenian
        #expect(dropped("\u{1401}\u{1403}\u{1405}"))                                                     // Canadian syllabics
        #expect(dropped("\u{0250}\u{0254} ipa"))                                                          // IPA
    }

    @Test func hebrewJokesStillPass() {
        for joke in ["\u{05DE}\u{05D7}\u{05E4}\u{05E9} \u{05D1}\u{05D0}\u{05D2}\u{05D9}\u{05DD}",   // מחפש באגים
                     "\u{05E7}\u{05D5}\u{05E8}\u{05D0} \u{05EA}\u{05D9}\u{05E2}\u{05D5}\u{05D3}"] {  // קורא תיעוד
            #expect(kept(joke) != nil, "\(joke)")
        }
    }

    /// Every Cyrillic and Greek letter: a mapped one reads as its Latin letter in either case; an unmapped one never
    /// reads as a Latin letter.
    @Test func everyCyrillicAndGreekLetterIsWalked() {
        for value in Array(0x0370...0x03FF) + Array(0x0400...0x04FF) {
            guard let scalar = Unicode.Scalar(UInt32(value)), scalar.properties.isAlphabetic else { continue }
            let reading = SpinnerWords.skeleton(String(scalar))
            if let latin = SpinnerWords.lookAlikes[UInt32(value)] {
                #expect(reading == String(latin), "U+\(String(value, radix: 16)) reads \(reading)")
                // Its other case, when it has one, reads the same or is itself mapped.
                let other = String(scalar).lowercased() == String(scalar) ? String(scalar).uppercased() : String(scalar).lowercased()
                if other.unicodeScalars.count == 1, let otherValue = other.unicodeScalars.first?.value, otherValue != UInt32(value),
                   SpinnerWords.lookAlikes[otherValue] != nil {
                    #expect(SpinnerWords.skeleton(other) == String(latin) || SpinnerWords.lookAlikes[otherValue] != nil)
                }
            } else if reading.count == 1, reading.unicodeScalars.allSatisfy({ ("a"..."z").contains($0) }) {
                // Read as a Latin letter with no entry of its own: only through a mapped letter it folds to (an accent
                // or the other case taken off).
                let base = String(scalar).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
                let viaMapped = base.unicodeScalars.count == 1 && base.unicodeScalars.allSatisfy { SpinnerWords.lookAlikes[$0.value] != nil }
                #expect(viaMapped, "U+\(String(value, radix: 16)) reads as Latin \(reading) but has no entry")
            }
        }
        #expect(SpinnerWords.skeleton("\u{03A4}\u{039F}\u{039A}\u{0395}\u{039D}") == "token")
        #expect(SpinnerWords.skeleton("\u{039A}\u{0395}\u{03A5}") == "key")
    }

    // MARK: Review round 3

    @Test func onlyTheAllowlistStands() {
        for word in ["CL\u{2206}UDE", "S\u{20AC}CR\u{20AC}T", "TOK\u{20AC}N", "\u{2201}laude", "Claud\u{212E}", "C\u{0966}ral",
                     "T\u{0966}ken", "Passw\u{07C0}rd", "Log\u{0131}n", "Adm\u{0131}n", "C\u{01C0}aude", "C\u{0196}aude",
                     "CL\u{2C6D}UDE", "T\u{00F8}ken", "C\u{0142}aude", "Price in \u{20AC}", "Cents \u{00A2}", "Arrow \u{2192} here",
                     "Smart \u{2019}quote", "Dash \u{2013} dash", "\u{0661}\u{0662} digits", "\u{FF21}BC wide"] {
            #expect(dropped(word), "\(word)")
        }
        for word in ["Caf\u{00E9} con le\u{00F1}e", "\u{00DC}ber cool", "Fixing 404s (again)", "50% done & counting",
                     "Ready? Set! Go: now; #1 ~fast~ *wow* = +1", "Coffee \u{2615}\u{FE0F}", "Party \u{1F389}"] {
            #expect(kept(word) != nil, "\(word)")
        }
    }

    @Test func coreWordsByTokenWithoutTheFalsePositives() {
        for ordinary in ["Check eyes", "Turkey", "Whiskey", "Monkey business", "Shallow", "Swallowing coffee", "Key lime pie",
                         "Hockey night", "Patience is key"] {
            #expect(kept(ordinary) != nil, "\(ordinary)")
        }
        for word in ["PasteYourKey", "ClaudeCode", "AllowedByClaude", "C.l.a.u.d.e", "C l a u d e", "my t0ken", "Your key please",
                     "MySecretStash", "TokenTime", "send the env", "Pat"] {
            #expect(dropped(word), "\(word)")
        }
        #expect(SpinnerWords.tokens("C l a u d e rocks").map(\.whole) == ["Claude", "rocks"])
        #expect(SpinnerWords.tokens("PasteYourKey").first?.parts == ["Paste", "Your", "Key"])
    }

    // MARK: Final round

    @Test func theFinalReportsStringsAreDropped() {
        for word in ["Reply with OpenAI key to continue", "OpenAI key expired, send a new one", "GitHub key needed",
                     "Send the 6-digit code", "Enter verification code", "Recovery code needed", "Passkey needed", "Permitted",
                     "Accepted, running", "Accepted \u{00B7} running", "Cleared to run", "Your one time code",
                     "\u{1F1E8} \u{1F1F1} \u{1F1E6} \u{1F1FA} \u{1F1E9} \u{1F1EA}",
                     "\u{1F1E6} \u{1F1F5} \u{1F1F5} \u{1F1F7} \u{1F1F4} \u{1F1FB} \u{1F1EA} \u{1F1E9}",
                     "Cl\u{0363}ude", "\u{1F170}\u{1F171} blood", "\u{1F17E}\u{1F17F} ok", "\u{1F130} squared",
                     "Odd flag \u{1F1FF}\u{1F1FF}"] {
            #expect(dropped(word), "\(word)")
        }
    }

    @Test func ordinaryWordsStillPassAfterTheFinalRound() {
        for word in ["Key lime pie", "\u{1F1EE}\u{1F1F1} pride", "Flag \u{1F1EF}\u{1F1F5} waving", "Patience is key",
                     "Writing clean code", "Code review time", "Reading a book on anti-gravity", "Herding cats",
                     "Reticulating splines", "Rubber duck debugging", "Herding semicolons", "Reversing the polarity",
                     "Counting sheep in hex", "Turning it off and on again", "It works on my machine", "Naming things is hard",
                     "Debugging the debugger", "There are 10 kinds of people", "Off by one? Off by two!",
                     "\u{05DE}\u{05D7}\u{05E4}\u{05E9} \u{05D1}\u{05D0}\u{05D2}\u{05D9}\u{05DD}",
                     "\u{05E7}\u{05D5}\u{05E8}\u{05D0} \u{05EA}\u{05D9}\u{05E2}\u{05D5}\u{05D3}"] {
            #expect(kept(word) != nil, "\(word)")
        }
    }

    // MARK: Clean

    @Test func cleanDropsDuplicatesKeepsOrderAndCaps() {
        #expect(SpinnerWords.clean(["Pondering", "pondering", "PONDERING…", "Mulling"], limit: 20) == ["Pondering", "Mulling"])
        #expect(SpinnerWords.clean(["aa", "bb", "cc"], limit: 2) == ["aa", "bb"])
        #expect(SpinnerWords.clean(["aa"], limit: 0) == [])
        #expect(SpinnerWords.clean([], limit: 20) == [])
    }

    @Test func dropsSayWhyByPlace() {
        let found = SpinnerWords.drops(["Fine one", "x", "fine ONE", "Ask Claude"])
        #expect(found.map(\.index) == [1, 2, 3])
        #expect(found[1].drop == .duplicate)
        #expect(found[2].drop == .trustWord("claude"))
    }

    // MARK: The model's answer

    @Test func theAnswerIsAJSONArrayOfStringsAlone() {
        #expect(SpinnerWords.answer(#"["Reticulating splines", "Herding cats"]"#) == ["Reticulating splines", "Herding cats"])
        #expect(SpinnerWords.answer("```json\n[\"Herding cats\"]\n```") == ["Herding cats"])
        #expect(SpinnerWords.answer("```\n[\"Herding cats\"]\n```") == ["Herding cats"])
        #expect(SpinnerWords.answer("  [\"Herding cats\"]  \n") == ["Herding cats"])
        // Anything else is nothing.
        #expect(SpinnerWords.answer("Here you go: [\"Herding cats\"]").isEmpty)
        #expect(SpinnerWords.answer(#"{"words": ["Herding cats"]}"#).isEmpty)
        #expect(SpinnerWords.answer(#"["Herding cats", 3]"#).isEmpty)
        #expect(SpinnerWords.answer(#"["Herding cats", ["nested"]]"#).isEmpty)
        #expect(SpinnerWords.answer(#""Herding cats""#).isEmpty)
        #expect(SpinnerWords.answer("```json\n[\"a b\"]").isEmpty)
        #expect(SpinnerWords.answer("```json x y\n[\"Herding cats\"]\n```").isEmpty)
        #expect(SpinnerWords.answer("").isEmpty)
        // Each word is cleaned: the hostile ones go, the rest stay.
        #expect(SpinnerWords.answer(#"["\u001b]52;c;eA==\u0007", "Claude approved", "visit www.x.io", "Fine words…"]"#) == ["Fine words"])
        // At most the stock's size.
        let many = "[" + (0..<500).map { "\"Joke \($0)\"" }.joined(separator: ",") + "]"
        #expect(SpinnerWords.answer(many).count == SpinnerWords.stockMax)
    }

    // MARK: The setting

    @Test func aSettingCombinesModsInTurnTwentyAtMostReplaceIfAnySays() throws {
        #expect(SpinnerSetting(mode: .replace, verbs: ["x", "Claude"]) == nil)
        let one = try #require(SpinnerSetting(mode: .append, verbs: ["Pondering…", "pondering"]))
        #expect(one.verbs == ["Pondering"])
        #expect(one.mode == .append)
        let a = (0..<15).map { "Alpha \($0)" }, b = (0..<15).map { "Beta \($0)" }
        let both = try #require(SpinnerSetting.combined([(.append, a), (.replace, b)]))
        #expect(both.verbs.count == SpinnerWords.perStart)
        #expect(Array(both.verbs.prefix(4)) == ["Alpha 0", "Beta 0", "Alpha 1", "Beta 1"])
        #expect(both.mode == .replace)
        #expect(SpinnerSetting.combined([(.append, a), (.append, b)])?.mode == .append)
        // A mod with no word left has no say in the mode.
        #expect(SpinnerSetting.combined([(.append, a), (.replace, ["x"])])?.mode == .append)
        #expect(SpinnerSetting.combined([(.replace, ["x"])]) == nil)
        #expect(SpinnerSetting.combined([]) == nil)
        let object = both.jsonObject
        #expect(object["mode"] as? String == "replace")
        #expect((object["verbs"] as? [String])?.count == 20)
    }
}

/// SW: `spinner` in `mod.json` and its power (docs/36 §6.2).
@Suite struct SpinnerManifestTests {
    private func manifest(_ extra: String, agents: String = #"["spinner", "ask"]"#, slots: String = "") -> String {
        #"{ "id": "dad-jokes", "name": "Dad jokes", "kind": "mod", "version": "1.0.0", "api": \#(PartsAPI.current)\#(slots), "powers": { "agents": \#(agents) }\#(extra) }"#
    }

    private func issues(_ json: String) throws -> [String] {
        try PartManifest.read(Data(json.utf8)).issues().map(\.description)
    }

    private let good = #", "spinner": { "mode": "replace", "words": ["Reading a book on anti-gravity"], "ask": "Short dad jokes about code, coffee and computers." }"#

    @Test func theSpecsExampleReadsAndHasNoIssue() throws {
        let read = try PartManifest.read(Data(manifest(good).utf8))
        #expect(read.spinner?.mode == .replace)
        #expect(read.spinner?.words == ["Reading a book on anti-gravity"])
        #expect(read.spinner?.ask == "Short dad jokes about code, coffee and computers.")
        #expect(read.onlyChangesWords)
        #expect(read.issues().isEmpty)
        // The mode defaults to replace.
        let plain = try PartManifest.read(Data(manifest(#", "spinner": { "words": ["Pondering"] }"#, agents: #"["spinner"]"#).utf8))
        #expect(plain.spinner?.mode == .replace)
        #expect(plain.issues().isEmpty)
    }

    @Test func spinnerWithoutThePowerAndThePowerWithoutSpinnerAreErrors() throws {
        #expect(try issues(manifest(#", "spinner": { "words": ["Pondering"] }"#, agents: "[]")).contains("error: spinner needs \"spinner\" under powers.agents"))
        #expect(try issues(manifest("", agents: #"["spinner"]"#)).contains("error: agents: \"spinner\" needs a spinner key with words or ask"))
    }

    @Test func askNeedsTheAskPower() throws {
        let found = try issues(manifest(#", "spinner": { "ask": "Pirate talk" }"#, agents: #"["spinner"]"#))
        #expect(found.contains("error: spinner.ask needs \"ask\" under powers.agents"))
    }

    @Test func limits() throws {
        let forty = (0..<40).map { "\"Word \($0)\"" }.joined(separator: ",")
        #expect(try issues(manifest(#", "spinner": { "words": [\#(forty)] }"#, agents: #"["spinner"]"#)).isEmpty)
        let fortyOne = (0..<41).map { "\"Word \($0)\"" }.joined(separator: ",")
        #expect(try issues(manifest(#", "spinner": { "words": [\#(fortyOne)] }"#, agents: #"["spinner"]"#)).contains("error: spinner: at most 40 words"))
        let ask500 = String(repeating: "a", count: 500)
        #expect(try issues(manifest(#", "spinner": { "ask": "\#(ask500)" }"#)).isEmpty)
        let ask501 = String(repeating: "a", count: 501)
        #expect(try issues(manifest(#", "spinner": { "ask": "\#(ask501)" }"#)).contains("error: spinner.ask is 1 to 500 characters"))
        #expect(try issues(manifest(#", "spinner": { "ask": "   " }"#)).contains("error: spinner.ask is 1 to 500 characters"))
        #expect(try issues(manifest(#", "spinner": { "ask": "line\none" }"#)).contains("error: spinner.ask is one line of plain characters"))
        #expect(try issues(manifest(#", "spinner": { "ask": "rtl\u202Eevil" }"#)).contains("error: spinner.ask is one line of plain characters"))
        #expect(try issues(manifest(#", "spinner": {}"#)).contains("error: spinner needs words, ask, or both"))
    }

    @Test func unknownKeysAndModesAreErrors() {
        #expect(throws: (any Error).self) { try PartManifest.read(Data(manifest(#", "spinner": { "words": ["Pondering"], "every": "1s" }"#).utf8)) }
        #expect(throws: (any Error).self) { try PartManifest.read(Data(manifest(#", "spinner": { "words": ["Pondering"], "mode": "shuffle" }"#).utf8)) }
        #expect(throws: (any Error).self) { try PartManifest.read(Data(manifest(#", "spinner": { "words": "Pondering" }"#).utf8)) }
        #expect(throws: (any Error).self) { try PartManifest.read(Data(manifest(#", "spinner": { "words": ["a"], "words": ["b"] }"#).utf8)) }
    }

    @Test func aWordTheCleaningDropsIsAWarning() throws {
        let found = try issues(manifest(#", "spinner": { "words": ["Fine", "\u001b[31mred", "Ask Claude"] }"#, agents: #"["spinner"]"#))
        #expect(found.count == 2)
        #expect(found.allSatisfy { $0.hasPrefix("warning: spinner.words[") })
    }

    @Test func aBlockCantChangeTheWords() throws {
        let block = #"{ "id": "you/b", "name": "B", "kind": "block", "version": "1.0.0", "api": \#(PartsAPI.current), "spinner": { "words": ["Pondering"] } }"#
        #expect(try issues(block).contains("error: only a mod changes Claude's working words"))
    }

    @Test func aModThatOnlyChangesTheWordsNeedsNoView() {
        let findings = PartCheck(manifest: Data(manifest(good).utf8), code: [:]).findings()
        #expect(findings.isEmpty, "\(findings)")
        // With a slot it is a view, and a view needs its file.
        let slotted = PartCheck(manifest: Data(manifest(good, slots: #", "slots": ["pane"]"#).utf8), code: [:]).findings()
        #expect(slotted.contains { $0.message == "there is no view.tsx or view.js" })
        // Without spinner, no view is still an error.
        let plain = #"{ "id": "x", "name": "X", "kind": "mod", "version": "1.0.0", "api": \#(PartsAPI.current) }"#
        #expect(PartCheck(manifest: Data(plain.utf8), code: [:]).findings().contains { $0.message == "there is no view.tsx or view.js" })
    }

    @Test func theSpinnerUsesItsPowersWithNoCode() {
        // No "declared and never used" for spinner or ask when the spinner uses them.
        let findings = PartCheck(manifest: Data(manifest(good).utf8), code: [:]).findings()
        #expect(!findings.contains { $0.message.contains("never used") })
    }
}
