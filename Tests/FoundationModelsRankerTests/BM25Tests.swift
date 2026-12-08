import Foundation
import FoundationModelsRanker
import Testing

/// BM25F-lite scoring tests, including the two field-weight constants
/// `BM25.primaryFieldWeight` / `BM25.bodyFieldWeight`.
struct BM25Tests {
    /// Reference Okapi BM25 term contribution, for hand-comparison against
    /// `BM25Corpus.score`.
    private func referenceTerm(
        n: Double, df: Double, tf: Double, documentLength: Double, averageDocumentLength: Double
    ) -> Double {
        let idf = log(1.0 + (n - df + 0.5) / (df + 0.5))
        let lengthNorm = BM25.k1 * (1.0 - BM25.b + BM25.b * documentLength / averageDocumentLength)
        return idf * tf * (BM25.k1 + 1.0) / (tf + lengthNorm)
    }

    @Test
    func singleTermMatchesHandComputed() {
        // 3-doc corpus, query "foo". doc lens 4, 2, 6 -> avgdl = 4.0.
        // "foo" appears in docs 0 and 1 -> df = 2, N = 3.
        let query = ["foo"]
        let corpus = BM25Corpus(
            queryTokens: query,
            documents: [
                (4, Set(["foo"])),
                (2, Set(["foo"])),
                (6, Set()),
            ]
        )
        let got = corpus.score(weightedTermFrequency: ["foo": 1.0], documentLength: 4, queryTokens: query)
        let want = referenceTerm(n: 3.0, df: 2.0, tf: 1.0, documentLength: 4.0, averageDocumentLength: 4.0)
        #expect(abs(got - want) < 1e-4)
    }

    @Test
    func twoTermMatchesHandComputed() {
        // Query "foo bar". df(foo)=2, df(bar)=1, N=3, avgdl=4.0.
        let query = ["foo", "bar"]
        let corpus = BM25Corpus(
            queryTokens: query,
            documents: [
                (4, Set(["foo", "bar"])),
                (2, Set(["foo"])),
                (6, Set()),
            ]
        )
        let got = corpus.score(
            weightedTermFrequency: ["foo": 1.0, "bar": 1.0], documentLength: 4, queryTokens: query
        )
        let want =
            referenceTerm(n: 3.0, df: 2.0, tf: 1.0, documentLength: 4.0, averageDocumentLength: 4.0)
            + referenceTerm(n: 3.0, df: 1.0, tf: 1.0, documentLength: 4.0, averageDocumentLength: 4.0)
        #expect(abs(got - want) < 1e-4)
    }

    @Test
    func rarerTermScoresHigher() {
        // Same tf/doc_len, but "rare" has df 1 vs "common" df 3.
        let query = ["rare", "common"]
        let corpus = BM25Corpus(
            queryTokens: query,
            documents: [
                (4, Set(["rare", "common"])),
                (4, Set(["common"])),
                (4, Set(["common"])),
            ]
        )
        let rare = corpus.score(weightedTermFrequency: ["rare": 1.0], documentLength: 4, queryTokens: ["rare"])
        let common = corpus.score(
            weightedTermFrequency: ["common": 1.0], documentLength: 4, queryTokens: ["common"]
        )
        #expect(rare > common)
    }

    @Test
    func higherWeightedTermFrequencyScoresHigher() {
        // Identical corpus and doc_len; only the weighted tf differs.
        let query = ["foo"]
        let corpus = BM25Corpus(queryTokens: query, documents: [(4, Set(["foo"])), (4, Set(["foo"]))])
        let high = corpus.score(weightedTermFrequency: ["foo": 3.0], documentLength: 4, queryTokens: query)
        let low = corpus.score(weightedTermFrequency: ["foo": 1.0], documentLength: 4, queryTokens: query)
        #expect(high > low)
    }

    @Test
    func primaryFieldMatchOutranksBodyOnlyMatchForSameTerm() {
        // Same corpus, same doc length; one doc's weighted tf comes from a
        // primary-field occurrence (x5), the other's from a body-field-only
        // occurrence (x1) of the same term. This test checks the two-field
        // weighting of BM25.swift.
        let query = ["parse"]
        let corpus = BM25Corpus(queryTokens: query, documents: [(4, Set(["parse"])), (4, Set(["parse"]))])
        let primaryFieldMatch = corpus.score(
            weightedTermFrequency: ["parse": BM25.primaryFieldWeight],
            documentLength: 4,
            queryTokens: query
        )
        let bodyOnlyMatch = corpus.score(
            weightedTermFrequency: ["parse": BM25.bodyFieldWeight],
            documentLength: 4,
            queryTokens: query
        )
        #expect(primaryFieldMatch > bodyOnlyMatch)
    }

    @Test
    func repeatedQueryTermNotDoubleCounted() {
        let query = ["foo", "foo"]
        let corpus = BM25Corpus(queryTokens: query, documents: [(4, Set(["foo"])), (4, Set())])
        let got = corpus.score(weightedTermFrequency: ["foo": 1.0], documentLength: 4, queryTokens: query)
        let want = referenceTerm(n: 2.0, df: 1.0, tf: 1.0, documentLength: 4.0, averageDocumentLength: 4.0)
        #expect(abs(got - want) < 1e-4)
    }

    @Test
    func emptyCorpusIsZero() {
        let query = ["foo"]
        let corpus = BM25Corpus(queryTokens: query, documents: [(Int, Set<String>)]())
        #expect(corpus.score(weightedTermFrequency: ["foo": 1.0], documentLength: 0, queryTokens: query) == 0.0)
    }

    @Test
    func fieldWeightConstantsWeightPrimaryFiveAndBodyOne() {
        // The primary field has a weight of ×5. The body field has a weight of ×1.
        #expect(BM25.primaryFieldWeight == 5.0)
        #expect(BM25.bodyFieldWeight == 1.0)
        #expect(BM25.primaryFieldWeight == BM25.bodyFieldWeight * 5.0)
    }
}

/// BM25 formula tests, and golden-ordering tests for fused BM25 + trigram
/// ranking.
struct BM25RankerTests {
    /// Reference Okapi BM25 term contribution, for hand-comparison against
    /// `BM25Corpus.score`.
    private func referenceTerm(
        n: Double, df: Double, tf: Double, documentLength: Double, averageDocumentLength: Double
    ) -> Double {
        let idf = log(1.0 + (n - df + 0.5) / (df + 0.5))
        let lengthNorm = BM25.k1 * (1.0 - BM25.b + BM25.b * documentLength / averageDocumentLength)
        return idf * tf * (BM25.k1 + 1.0) / (tf + lengthNorm)
    }

    @Test
    func bm25SingleTermMatchesHandComputed() {
        // 3-doc corpus, query "foo". doc lens 4, 2, 6 -> avgdl = 4.0.
        // "foo" appears in docs 0 and 1 -> df = 2, N = 3.
        let query = ["foo"]
        let corpus = BM25Corpus(
            queryTokens: query,
            documents: [
                (4, Set(["foo"])),
                (2, Set(["foo"])),
                (6, Set()),
            ]
        )
        let got = corpus.score(weightedTermFrequency: ["foo": 1.0], documentLength: 4, queryTokens: query)
        let want = referenceTerm(n: 3.0, df: 2.0, tf: 1.0, documentLength: 4.0, averageDocumentLength: 4.0)
        #expect(abs(got - want) < 1e-4)
    }

    @Test
    func bm25TwoTermMatchesHandComputed() {
        // Query "foo bar". df(foo)=2, df(bar)=1, N=3, avgdl=4.0.
        let query = ["foo", "bar"]
        let corpus = BM25Corpus(
            queryTokens: query,
            documents: [
                (4, Set(["foo", "bar"])),
                (2, Set(["foo"])),
                (6, Set()),
            ]
        )
        let got = corpus.score(
            weightedTermFrequency: ["foo": 1.0, "bar": 1.0], documentLength: 4, queryTokens: query
        )
        let want =
            referenceTerm(n: 3.0, df: 2.0, tf: 1.0, documentLength: 4.0, averageDocumentLength: 4.0)
            + referenceTerm(n: 3.0, df: 1.0, tf: 1.0, documentLength: 4.0, averageDocumentLength: 4.0)
        #expect(abs(got - want) < 1e-4)
    }

    @Test
    func bm25RarerTermScoresHigher() {
        // Same tf/doc_len, but "rare" has df 1 vs "common" df 3.
        let query = ["rare", "common"]
        let corpus = BM25Corpus(
            queryTokens: query,
            documents: [
                (4, Set(["rare", "common"])),
                (4, Set(["common"])),
                (4, Set(["common"])),
            ]
        )
        let rare = corpus.score(weightedTermFrequency: ["rare": 1.0], documentLength: 4, queryTokens: ["rare"])
        let common = corpus.score(
            weightedTermFrequency: ["common": 1.0], documentLength: 4, queryTokens: ["common"]
        )
        #expect(rare > common)
    }

    @Test
    func bm25HighWeightFieldScoresHigher() {
        // Identical corpus and doc_len; only the weighted tf differs.
        let query = ["foo"]
        let corpus = BM25Corpus(queryTokens: query, documents: [(4, Set(["foo"])), (4, Set(["foo"]))])
        let high = corpus.score(weightedTermFrequency: ["foo": 3.0], documentLength: 4, queryTokens: query)
        let low = corpus.score(weightedTermFrequency: ["foo": 1.0], documentLength: 4, queryTokens: query)
        #expect(high > low)
    }

    @Test
    func bm25PrimaryFieldMatchOutranksBodyOnlyMatchForSameTerm() {
        // Same corpus, same doc length; one doc's weighted tf comes from a
        // primary-field occurrence (x5), the other's from a body-field-only
        // occurrence (x1) of the same term. This test checks the two-field
        // weighting of BM25.swift.
        let query = ["parse"]
        let corpus = BM25Corpus(queryTokens: query, documents: [(4, Set(["parse"])), (4, Set(["parse"]))])
        let primaryFieldMatch = corpus.score(
            weightedTermFrequency: ["parse": BM25.primaryFieldWeight],
            documentLength: 4,
            queryTokens: query
        )
        let bodyOnlyMatch = corpus.score(
            weightedTermFrequency: ["parse": BM25.bodyFieldWeight],
            documentLength: 4,
            queryTokens: query
        )
        #expect(primaryFieldMatch > bodyOnlyMatch)
    }

    @Test
    func bm25RepeatedQueryTermNotDoubleCounted() {
        let query = ["foo", "foo"]
        let corpus = BM25Corpus(queryTokens: query, documents: [(4, Set(["foo"])), (4, Set())])
        let got = corpus.score(weightedTermFrequency: ["foo": 1.0], documentLength: 4, queryTokens: query)
        let want = referenceTerm(n: 2.0, df: 1.0, tf: 1.0, documentLength: 4.0, averageDocumentLength: 4.0)
        #expect(abs(got - want) < 1e-4)
    }

    @Test
    func bm25EmptyCorpusIsZero() {
        let query = ["foo"]
        let corpus = BM25Corpus(queryTokens: query, documents: [(Int, Set<String>)]())
        #expect(corpus.score(weightedTermFrequency: ["foo": 1.0], documentLength: 0, queryTokens: query) == 0.0)
    }

    // MARK: - Golden ordering: fused BM25 + trigram ranking

    @Test
    func fusedBm25AndTrigramSignalsRankPrimaryFieldMatchFirst() {
        // Two documents share the query term "parse" in their body field,
        // but only "strong" also has it in the primary field (weight x5)
        // and an exact-identifier trigram match; RRF fusion of the BM25 and
        // trigram rankings puts "strong" first.
        let query = ["parse"]
        let corpus = BM25Corpus(queryTokens: query, documents: [(6, Set(["parse"])), (6, Set(["parse"]))])
        let strongBm25 = corpus.score(
            weightedTermFrequency: ["parse": BM25.primaryFieldWeight + BM25.bodyFieldWeight],
            documentLength: 6,
            queryTokens: query
        )
        let mediocreBm25 = corpus.score(
            weightedTermFrequency: ["parse": BM25.bodyFieldWeight],
            documentLength: 6,
            queryTokens: query
        )
        let strongTrigram = Trigram.dice(query: "parse", target: "parse")
        let mediocreTrigram = Trigram.dice(query: "parse", target: "the config value is read lazily later on")

        // Assert the per-signal claim directly, so this golden-ordering
        // test is self-evidently testing what it claims — not just
        // inferring it from the ranking arrays built below.
        #expect(strongBm25 > mediocreBm25)
        #expect(strongTrigram > mediocreTrigram)

        let bm25Ranking = [0, 1]
        let trigramRanking = [0, 1]

        let fused = RRF.fuse(rankedLists: [bm25Ranking, trigramRanking], weights: [1.0, 1.0])
        #expect(fused[0]! > fused[1]!)
    }

    // MARK: - The order of the sum

    /// Eight query terms, each in two of four documents. The weighted term
    /// frequencies were chosen so that the order of the sum changes its last bits:
    /// about 99.5% of the orders of these eight terms give other bits than the
    /// query order (measured on 20,000 random orders with IEEE doubles). So a
    /// return to the `Set` order fails the first test below in almost each process.
    private static let orderQuery = [
        "delta", "alpha", "hotel", "echo", "golf", "charlie", "foxtrot", "bravo",
    ]
    private static let orderCorpus = BM25Corpus(
        queryTokens: orderQuery,
        documents: [
            (7, Set(orderQuery)),
            (3, Set(["alpha", "delta", "golf"])),
            (11, Set(["bravo", "foxtrot"])),
            (5, Set(["echo", "charlie", "hotel"])),
        ]
    )
    private static let orderFrequency: [String: Double] = [
        "delta": 2.81, "alpha": 0.63, "hotel": 2.16, "echo": 0.33,
        "golf": 4.53, "charlie": 1.36, "foxtrot": 1.48, "bravo": 4.73,
    ]

    /// The hand sum of the terms in the given order, with the arithmetic of
    /// `BM25Corpus.score`.
    private func handSum(_ terms: [String]) -> Double {
        let averageLength = (7.0 + 3.0 + 11.0 + 5.0) / 4.0
        var sum = 0.0
        for term in terms {
            sum += referenceTerm(
                n: 4, df: 2, tf: Self.orderFrequency[term]!, documentLength: 7,
                averageDocumentLength: averageLength)
        }
        return sum
    }

    /// The score adds the distinct terms in the order of their first occurrence
    /// in `queryTokens`, so it is the same in each process. A `Set` order is
    /// seeded at random in each process, and a sum in that order could differ in
    /// its last bits after a restart. The bits are compared, not a tolerance.
    @Test
    func theSumIsInTheOrderOfTheFirstOccurrenceOfEachTerm() {
        let score = Self.orderCorpus.score(
            weightedTermFrequency: Self.orderFrequency, documentLength: 7,
            queryTokens: Self.orderQuery)

        #expect(score.bitPattern == handSum(Self.orderQuery).bitPattern)
        // The data shows the order: another order gives other bits.
        #expect(handSum(Array(Self.orderQuery.reversed())).bitPattern != score.bitPattern)
    }

    /// A repeated term counts one time, at its first place.
    @Test
    func aRepeatedTermCountsOneTimeAtItsFirstPlace() {
        let score = Self.orderCorpus.score(
            weightedTermFrequency: Self.orderFrequency, documentLength: 7,
            queryTokens: Self.orderQuery + ["alpha", "delta"])

        #expect(score.bitPattern == handSum(Self.orderQuery).bitPattern)
    }
}
