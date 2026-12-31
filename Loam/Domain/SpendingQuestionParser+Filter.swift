#if ASK_LOAM
import Foundation

extension SpendingQuestionParser {
    // MARK: Words with a meaning of their own

    static let exclusionPhrases = [
        "bez", "oprocz", "procz", "poza", "pomijajac", "wylaczajac", "nie liczac", "z wyjatkiem",
        "without", "except", "excluding", "besides", "not counting|including", "other than", "apart from",
    ]

    /// Uses every "without" and says which words each is about, nil when there is none. It ends where the question
    /// goes on: "without Lidl, how much did I spend on groceries" still asks about groceries.
    static func takeExclusions(_ question: inout SpendingQuestionWords) -> Set<Int>? {
        var phrases: [Range<Int>] = []
        while let phrase = question.take(exclusionPhrases) { phrases.append(phrase) }
        guard !phrases.isEmpty else { return nil }
        let openers: Set<String> = ["ile", "how", "what", "where", "when", "gdzie", "kiedy", "co", "pokaz", "show"]
        var excluded: Set<Int> = []
        for phrase in phrases {
            var hasNamedSomething = false
            for index in phrase.upperBound..<question.words.count {
                let word = question.words[index].normalized
                if phrases.contains(where: { $0.contains(index) }) { break }
                let isSpending = question.matches(spendingWords, at: index)
                if hasNamedSomething {
                    let goesOn = ["na", "on"].contains(word) && !joiners.contains(question.words[index - 1].normalized)
                        && index + 1 < question.words.count && !question.isUsed(index + 1)
                    if isSpending || openers.contains(word) || goesOn { break }
                }
                excluded.insert(index)
                if !question.isUsed(index), !isSpending && !plainWords.contains(word) || isShoppingItself(index, in: question) { hasNamedSomething = true }
            }
        }
        return excluded
    }

    private static let shoppingWords = ["zakupy", "shopping"]

    /// "Without shopping" leaves out the category, "without shopping at Lidl" only the shop.
    private static func isShoppingItself(_ index: Int, in question: SpendingQuestionWords) -> Bool {
        guard shoppingWords.contains(where: { SpendingWords.isSame($0, question.words[index].normalized) }) else { return false }
        func isNamed(_ index: Int) -> Bool {
            index < question.words.count && !question.isUsed(index) && !question.words[index].isAfterComma && !plainWords.contains(question.words[index].normalized)
        }
        let isPlaced = index + 1 < question.words.count
            && ["at", "in", "from", "on", "for", "w", "we", "z", "ze", "u", "na"].contains(question.words[index + 1].normalized)
        return !isNamed(index + 1) && !(isPlaced && isNamed(index + 2))
    }

    /// Left over, these change the question into one that isn't answered here.
    static let unsupportedWords = [
        "tydzien|tygodni*|week|weeks|weekly|weekend*", "day|days|dni|dnia|dzien", "month|months|miesiac*|miesiec*", "rok|roku|lat|lata|year|years", "poniedzial*|wtork*|srody|czwartk*|piatk*|sobot*|niedziel*", "mondays|tuesdays|wednesdays|thursdays|fridays|saturdays|sundays",
        "quarter*|kwartal*", "pierwsz*|first|half|polow*|drugi*|second", "poczatk*|konca|koniec|koncu|beginning|end",
        "ponad|powyzej|ponizej|over|above|under|below|between|miedzy", "until|till|since|od", "nie|not|never|nigdy", "zaoszcz*|oszcz*|save|saving|savings",
        "budzet*|budget*|limit*", "zarob*|zarabia*|earn*|income|przychod*", "before|after|przed|po", "za duzo|malo", "too much|little", "moge|moglbym|moglabym|powinienem|powinnam|should|afford", "track", "zostalo|zostanie|left|remaining",
        "percent|procent*", "niz zwykle|zazwyczaj", "than usual|usually|normal", "can|could i|we", "kto wyda*|zaplac*|placi*", "who spen*|paid|pays",
    ]

    /// Any of these makes a question one about spending.
    static let spendingWords = [
        "wyda*", "wydat*", "spend*|spent", "koszt*|cost|costs|costing", "zaplac*|place|placi|placil*|placimy|placic|platno*|paid|pay|paying|payment*", "kupi*|kupow*|bought|buy", "zakup*|shopping|purchase*",
        "expense*|transak*|transaction*", "ile", "how much", "poszlo",
    ]

    /// Words that don't change what is asked. Anything not here and not understood is searched for.
    static let plainWords: Set<String> = [
        "a", "i", "oraz", "lub", "albo", "ale", "to", "ten", "ta", "te", "tym", "sie", "co", "czy", "jak", "jaki", "jaka", "jakie", "jakich", "jakim", "jakiej", "ktore", "ktory", "ktorych", "ktorym", "ktorej", "ktora", "wedlug", "wg", "chodze", "chodzilem", "chodzilam", "ile", "ilu",
        "w", "we", "na", "z", "ze", "za", "o", "u", "przy", "dla", "przez", "ja", "mi", "mnie", "mna", "moj", "moja", "moje", "moich", "mam", "mialem", "mialam",
        "jest", "sa", "byl", "byla", "bylo", "byly", "bylem", "bylam", "bywam", "prosze", "pokaz", "powiedz", "podaj", "daj", "wymien", "policz", "sprawdz",
        "wszystko", "wszystkie", "wszystkich", "razem", "lacznie", "suma", "sume", "sumie", "calosc", "kwota", "kwote", "pieniadze", "pieniedzy", "kasy", "kasa", "kase", "hajs", "hajsu", "forsa", "forsy", "changing", "change",
        "tylko", "juz", "zwykle", "ciagu", "przeciagu", "okresie", "mniej", "wiecej", "niz", "porownaniu", "porownaj", "porownanie", "roznica", "roznice", "stosunku",
        "wzgledem", "vs", "versus", "hej", "czesc", "loam", "ai", "dotad", "dotychczas", "zl", "pln",
        "the", "an", "my", "me", "we", "our", "us", "you", "your", "it", "its", "s", "m", "ve", "ll", "d", "re", "is", "are", "was", "were", "am", "be", "been",
        "do", "does", "did", "have", "has", "had", "can", "could", "will", "would", "how", "much", "many", "what", "which", "who", "whom", "that", "this", "these",
        "in", "on", "at", "of", "for", "from", "by", "with", "and", "or", "than", "more", "less", "as", "so", "far", "just", "only", "please", "hey", "hi",
        "show", "tell", "give", "list", "find", "calculate", "check", "all", "total", "totals", "altogether", "overall", "sum", "amount", "money",
        "compare", "compared", "comparison", "difference", "against", "about", "go", "goes", "going", "gone", "went", "usually", "during", "within", "course", "typically", "currently", "there",
        "kto", "komu", "kogo", "somebody", "someone", "anyone", "ktos", "jestem", "jeszcze", "still", "robie", "robilem", "robilam", "zrobilem", "zrobilam", "visit", "visited", "go", "been",
        "spending", "money", "people", "ludzie", "osoby", "teraz", "now", "obecnie", "aktualnie", "kiedy", "when", "last",
    ]

    // MARK: Categories

    /// Everyday words for the built-in categories. Longer phrases come first; "food" is both of its categories.
    static let categoryWords: [(String, [ExpenseCategory])] = [
        ("jedzeni*|jadl*|jem|jesc na miescie|wynos", [.dining]), ("eating|dining out", [.dining]), ("dining|restaurac*|restaurant*|knajp*|takeaway*|takeout", [.dining]),
        ("zakup* spozywcz*", [.groceries]), ("artykul* spozywcz*", [.groceries]), ("spozywcz*|spozywka|spozywke|grocer*", [.groceries]),
        ("jedzeni*|zywnosc*|food", [.groceries, .dining]),
        ("transport*|komunikacj*|dojazd*|commut*", [.transport]), ("mieszkani*|housing", [.housing]),
        ("rachunk*|oplat*|bills|utilities", [.utilities]), ("zdrowi*|health|healthcare", [.health]),
        ("rozryw*|entertainment", [.entertainment]), ("podroz*|wakacj*|wyjazd*|travel|traveling|travelling|vacation*|holidays", [.travel]),
    ]

    /// The single words of `kindRules`.
    private static let kindWords = kindRules.flatMap(\.1).joined().flatMap { $0.split(separator: " ").map(String.init) }
    private static let beforeNames: Set<String> = [
        "at", "in", "from", "on", "w", "we", "z", "ze", "u", "na", "with", "without", "except", "bez", "oprocz",
        "vs", "versus", "than", "niz", "and", "or", "i", "oraz", "lub", "albo", "a", "czy", "compare", "porownaj", "about",
    ]

    /// The words of names such as "at Travel Planet" or "at New Balance", where only part of the name means something else.
    static func shopNamesWithKnownWords(in question: SpendingQuestionWords, among categories: [SpendCategory]) -> Set<Int> {
        let named = categories.map { SpendingWords.split($0.displayName) }
        func isCategoryWord(_ index: Int) -> Bool {
            question.matches(categoryWords.map(\.0), at: index)
                || named.contains { $0.contains { SpendingWords.isSame($0, question.words[index].normalized) } }
        }
        func isKindWord(_ index: Int) -> Bool { question.matches(kindWords, at: index) }
        func isUnsupportedWord(_ index: Int) -> Bool { question.matches(unsupportedWords, at: index) }
        var found: Set<Int> = []
        for index in question.words.indices {
            var before = index - 1
            if before > 0, question.words[before].normalized == "the" { before -= 1 }
            let opener = before >= 0 ? question.words[before].normalized : ""
            // Every question starts with a capital, so its first word says nothing when it is a known one.
            guard index == 0 ? !isCategoryWord(0) && !isKindWord(0) && !isUnsupportedWord(0) : beforeNames.contains(opener) else { continue }
            let run = question.words[index...].indices.prefix { next in
                let word = question.words[next]
                // After "at" comes a place however it is written; elsewhere the capitals tell.
                return !question.isUsed(next) && (next == index || !word.isAfterComma) && !plainWords.contains(word.normalized)
                    && !question.matches(spendingWords, at: next) && (opener == "at" || word.original.first?.isUppercase == true)
            }
            let isACategory = named.contains { name in
                name.count == run.count && zip(name, run).allSatisfy { SpendingWords.isSame($0, question.words[$1].normalized) }
            }
            // "At Lidl groceries" names the shop first; "at travel planet" can only be one name.
            let isCapitalized = run.allSatisfy { question.words[$0].original.first?.isUppercase == true }
            let isOneName = opener != "at" || isCategoryWord(index) || isCapitalized
            // "At Lidl under 100" is a limit; only capitals make "Under Armour" a name.
            let hasAKnownWord = run.contains { isCategoryWord($0) || isKindWord($0) || isCapitalized && isUnsupportedWord($0) }
            let isOnlyKnownWords = run.allSatisfy(isCategoryWord) || run.allSatisfy(isKindWord) || run.allSatisfy(isUnsupportedWord)
            if run.count > 1, !isACategory, isOneName, hasAKnownWord, !isOnlyKnownWords { found.formUnion(run) }
        }
        return found
    }

    static func takeCategories(
        _ question: inout SpendingQuestionWords, excluding excluded: Set<Int>, among categories: [SpendCategory], into filter: inout SpendingFilter
    ) -> [Int] {
        var places: [Int] = []
        func add(_ found: [SpendCategory], at index: Int) {
            if excluded.contains(index) {
                filter.excludedCategories += found.filter { !filter.excludedCategories.contains($0) }
            } else {
                places.append(index)
                filter.categories += found.filter { !filter.categories.contains($0) }
            }
        }
        // "zakupy spożywcze" is one thing, although "Zakupy" is a category too.
        for (phrase, builtIns) in categoryWords where phrase.contains(" ") {
            while let range = question.take([phrase]) { add(builtIns.map(SpendCategory.builtIn), at: range.lowerBound) }
        }
        let leftOutShopping = excluded.filter { isShoppingItself($0, in: question) }
        // The member's own names go next, the longest first.
        let named = Dictionary(grouping: categories) { SpendingWords.split($0.displayName) }
            .filter { !$0.key.isEmpty }
            .sorted { ($0.key.count, $1.key.joined()) > ($1.key.count, $0.key.joined()) }
        for (name, sharing) in named {
            // "zakupy w Biedronce" is what people call any spending; only "na zakupy" and "bez zakupów" are the category.
            let isEveryday = name.count == 1 && shoppingWords.contains(name[0])
            while let range = question.find(name, introduced: isEveryday, or: leftOutShopping) {
                question.use(range)
                // Two names can differ only in accents; the one spelled exactly like the question wins, else both count.
                let written = question.original(range)
                let exact = sharing.filter { $0.displayName.caseInsensitiveCompare(written) == .orderedSame }
                add(exact.isEmpty ? sharing : exact, at: range.lowerBound)
            }
        }
        // The same in the language the category isn't shown in.
        for word in shoppingWords {
            while let range = question.find([word], introduced: true, or: leftOutShopping) {
                question.use(range)
                add([.builtIn(.shopping)], at: range.lowerBound)
            }
        }
        for (phrase, builtIns) in categoryWords where !phrase.contains(" ") {
            while let range = question.take([phrase]) { add(builtIns.map(SpendCategory.builtIn), at: range.lowerBound) }
        }
        return places
    }

    // MARK: Free text

    /// Whatever wasn't understood is a shop or a thing: "w Biedronce", "na kawę".
    static func takeText(
        _ question: inout SpendingQuestionWords, excluding excluded: Set<Int>, aboutPeople: Bool, into filter: inout SpendingFilter
    ) -> [Int] {
        // "Compare Lidl with Biedronka" is about two shops.
        let separators = question.contains(["porown*|compar*|roznic*|difference"])
            ? joiners.union(thingComparers).union(["with", "to", "z", "ze", "do", "a"]) : joiners.union(thingComparers)
        var places: [Int] = []
        var lastIndex: Int?
        for index in question.words.indices where !question.isUsed(index) {
            let word = question.words[index]
            // "Who owes Will?" is about someone called Will.
            let isAPerson = aboutPeople && index > 0 && word.original.count > 1 && word.normalized != "loam"
                && word.original.first?.isUppercase == true && word.original != word.original.uppercased()
            guard isAPerson || !plainWords.contains(word.normalized), !question.matches(spendingWords, at: index) else { continue }
            let isExcluded = excluded.contains(index)
            // "kawa ze Starbucksa" is one search with both words; "kawa i herbata" is two.
            let gap = lastIndex.map { ($0 + 1)..<index } ?? index..<index
            // Little words belong to a name, as in "Bank of America"; a comma, an "and" or another "without" ends it.
            let startsNew = lastIndex == nil || word.isAfterComma || isExcluded && gap.contains { !excluded.contains($0) }
                || question.words[gap].contains { separators.contains($0.normalized) }
            if isExcluded {
                // Each excluded thing goes on its own, or leaving out rent and Lidl would leave out neither.
                add(word.original, to: &filter.excludedNames, startsNew: startsNew)
            } else {
                add(word.original, to: &filter.names, startsNew: startsNew)
                places.append(index)
            }
            lastIndex = index
        }
        return places
    }

    static func add(_ word: String, to names: inout [String], startsNew: Bool) {
        if startsNew || names.isEmpty { names.append(word) } else { names[names.count - 1] += " " + word }
    }
}
#endif
