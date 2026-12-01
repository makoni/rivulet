// Ported from Miniflux internal/reader/readingtime/readingtime_test.go (Apache-2.0); adapted for
// Swift/SQLite. The zero-allocation test is not ported: it checks a Go runtime property that a Swift
// test cannot read.

import Testing
@testable import RivuletCore

/// The samples the original calls `samples`. The original indents each line with a tab inside a raw
/// string, which the Swift literal drops; the CJK half counts that whitespace as characters, and the
/// counts land in the same minute either way (the Korean sample is 2,492 characters there and 2,479
/// here, both five minutes at 500 a minute).
private let samples: [String: String] = [
    "shortenglish": "This is a short paragraph in english, less than 250 chars.",
    "shortchinese": " 労問委格名町違載式新青脂通由。割止書円画民京般著治登門画拡下。有国同観教田美森素説砂者徴多。上治速相支存色分繰年活元事集遣逆山",
    "english": """
    In turpis lacus, sollicitudin non accumsan sed, suscipit eget magna. Morbi id
    neque enim. Aenean ac lacus consectetur, accumsan elit ac, suscipit dui. Donec
    congue mi et nisl bibendum, venenatis fringilla orci tristique. Nullam ullamcorper
    cursus justo, ac iaculis ante euismod a. Fusce dapibus lacus arcu, consectetur
    porttitor odio finibus ac. Integer dictum faucibus egestas. Etiam magna diam, placerat
    sed velit vitae, lobortis accumsan nisi. Sed viverra dui in odio commodo dapibus.
    Sed pulvinar metus finibus, hendrerit diam eu, faucibus lectus. Mauris est tellus,
    convallis et velit sit amet, convallis sagittis nunc. Quisque at ex leo. Donec eget leo
    vel nibh porta molestie. Aenean pellentesque purus non laoreet aliquam.

    In feugiat eget arcu nec sodales. Nunc rutrum felis in tellus venenatis, sit
    amet tincidunt augue varius. Nunc nec dignissim quam. In euismod gravida rhoncus.
    Vivamus eget nibh sed diam malesuada facilisis. Donec ac convallis elit. Fusce
    fermentum tincidunt est. Nunc viverra, eros in gravida convallis, ex augue vehicula
    magna, sed tincidunt metus sem et mauris. In pretium purus odio, a auctor tellus
    ornare vel. Donec ac dolor pulvinar, placerat elit eget, ultrices nisi. Donec
    tincidunt magna eget pretium sodales. In urna lorem, consectetur in fringilla eget,
    rutrum et erat. Proin fringilla, lectus eget commodo consequat, est massa lacinia
    lorem, ut ultricies nunc erat id sapien.

    Lorem ipsum dolor sit amet, consectetur adipiscing elit. Fusce fermentum id
    sem sed commodo. Ut eget mauris eu lectus mollis aliquam. Fusce convallis, quam
    vel volutpat aliquet, nunc sem rhoncus magna, a iaculis enim ex nec neque.
    Suspendisse vel imperdiet leo. Quisque ultrices semper commodo. Pellentesque nec libero et
    mauris gravida porta vitae id nunc. Fusce sed sem sed augue gravida ultricies at nec
    turpis. Sed semper eu urna sit amet malesuada. Suspendisse blandit condimentum elit,
    in scelerisque tellus convallis eu. Nunc eleifend sem et mauris vestibulum
    mattis. Praesent ultricies pellentesque eros non posuere.
    """,
    "chinese": """
    労問委格名町違載式新青脂通由。割止書円画民京般著治登門画拡下。有国同観教田美森素説砂者徴多。上治速相支存色分繰年活元事集遣逆山。身消年森発世財間世変悲原記潟旅好手真今。現通浪口特愛始信川節身方一表著購。郁不使権草定内防並要更一条露加。載交源図訴際属年券重供健三洗。事北残却女鮎朝分要廷込宣政愛無投事。

    問警技亮参沼洗請米物模人。誰探重午局新戦報投性病庭。典向載問千著書故表視新権最石車音端乏大。白僚三掲局係仕表広無旧見要最裁。額寄済生年余講前本次載隊劇。権成観始応泉早高拓了経地本稼室目犯井出。暮載必広傷内校岡公南散広転行別釈。康運行関本掲隠泉傷退報告。独変年換差取予口男旅挑講禁姿。出芳工類胸管払時済潟髪内豊。

    康浴部問玲玉追球化就店岡問画路投。施先太業阪能敏所陸不供探掲方用。手右演社援発示竹育対橋除際愛功旬転好使公。利時改本項輸属嘆員複携者地剤。天政朝戸祝言月接住世黙極者議編連。囲淑覧重弾必治物健賄開頂外称豊開名銀戸院。政稿調励廃演手生告題営味董演何南峰貨。学横公得行提大品回猿齢利込家前役把煎。天代者内身慢作業署間地日。

    中個興本広坂態掲神中能等無滞長対。号処月画界意気様党目購栃欠歌暮。一耳供意盛四俊健必財下画例本判著堺要北王。宮大攻人水一備治首闘振円分建前趣校。目少供午見掲岡安画入情薦続土世始。診読格七久改急目斉実配正。性止月模多様更社発掲雪奇芸量全兵経負。予転済反問止下生買再無旅的。模治明以共会必華浅知館版領送。
    """,
    "korean": """
    세계 인권 선언(世界人權宣言, 영어: Universal Declaration of Human Rights, UDHR)은 1948년 12월 10일 파리에서 열린 제3회 유엔 총회에서 채택된 인권에 관한 세계 선언문이다.[1] 2차 세계대전 전후로 전 세계에 만연하였던 인권침해 사태에 대한 인류의 반성을 촉구하고, 모든 인간의 기본적 권리를 존중해야 한다는 유엔 헌장의 취지를 구체화 하였다.[2] 시민적, 정치적 권리가 중심이지만 노동자의 단결권, 교육에 관한 권리, 예술을 향유할 권리 등 경제적, 사회적, 문화적 권리에 대하여서도 규정하고 있다.[1]
    초안은 1946년 존 험프리가 작성하였다.[3] 인권선언문은 전문과 본문의 30개 조에 개인의 기본적인 자유와 함께 노동권적 권리, 생존권적 권리를 오늘날의 진보적인 국가의 헌법에서 규정하는 인권보장과 같이 자세히 규정하고 있다.[4] 프랑스 파리 샤요 궁(Palais de Chaillot)에서 열린 3번째 회의에서 당시 국제연합 가입국 58개 국가 중 48개 국가가 찬성하여 유엔 총회 결의 217 A (III)로 승인되었다.
    초안은 1946년 존 험프리가 작성하였다.[3] 인권선언문은 전문과 본문의 30개 조에 개인의 기본적인 자유와 함께 노동권적 권리, 생존권적 권리를 오늘날의 진보적인 국가의 헌법에서 규정하는 인권보장과 같이 자세히 규정하고 있다.[4] 프랑스 파리 샤요 궁(Palais de Chaillot)에서 열린 3번째 회의에서 당시 국제연합 가입국 58개 국가 중 48개 국가가 찬성하여 유엔 총회 결의 217 A (III)로 승인되었다.
    초안은 1946년 존 험프리가 작성하였다.[3] 인권선언문은 전문과 본문의 30개 조에 개인의 기본적인 자유와 함께 노동권적 권리, 생존권적 권리를 오늘날의 진보적인 국가의 헌법에서 규정하는 인권보장과 같이 자세히 규정하고 있다.[4] 프랑스 파리 샤요 궁(Palais de Chaillot)에서 열린 3번째 회의에서 당시 국제연합 가입국 58개 국가 중 48개 국가가 찬성하여 유엔 총회 결의 217 A (III)로 승인되었다.
    초안은 1946년 존 험프리가 작성하였다.[3] 인권선언문은 전문과 본문의 30개 조에 개인의 기본적인 자유와 함께 노동권적 권리, 생존권적 권리를 오늘날의 진보적인 국가의 헌법에서 규정하는 인권보장과 같이 자세히 규정하고 있다.[4] 프랑스 파리 샤요 궁(Palais de Chaillot)에서 열린 3번째 회의에서 당시 국제연합 가입국 58개 국가 중 48개 국가가 찬성하여 유엔 총회 결의 217 A (III)로 승인되었다.
    초안은 1946년 존 험프리가 작성하였다.[3] 인권선언문은 전문과 본문의 30개 조에 개인의 기본적인 자유와 함께 노동권적 권리, 생존권적 권리를 오늘날의 진보적인 국가의 헌법에서 규정하는 인권보장과 같이 자세히 규정하고 있다.[4] 프랑스 파리 샤요 궁(Palais de Chaillot)에서 열린 3번째 회의에서 당시 국제연합 가입국 58개 국가 중 48개 국가가 찬성하여 유엔 총회 결의 217 A (III)로 승인되었다.
    초안은 1946년 존 험프리가 작성하였다.[3] 인권선언문은 전문과 본문의 30개 조에 개인의 기본적인 자유와 함께 노동권적 권리, 생존권적 권리를 오늘날의 진보적인 국가의 헌법에서 규정하는 인권보장과 같이 자세히 규정하고 있다.[4] 프랑스 파리 샤요 궁(Palais de Chaillot)에서 열린 3번째 회의에서 당시 국제연합 가입국 58개 국가 중 48개 국가가 찬성하여 유엔 총회 결의 217 A (III)로 승인되었다.
    초안은 1946년 존 험프리가 작성하였다.[3] 인권선언문은 전문과 본문의 30개 조에 개인의 기본적인 자유와 함께 노동권적 권리, 생존권적 권리를 오늘날의 진보적인 국가의 헌법에서 규정하는 인권보장과 같이 자세히 규정하고 있다.[4] 프랑스 파리 샤요 궁(Palais de Chaillot)에서 열린 3번째 회의에서 당시 국제연합 가입국 58개 국가 중 48개 국가가 찬성하여 유엔 총회 결의 217 A (III)로 승인되었다.
    초안은 1946년 존 험프리가 작성하였다.[3] 인권선언문은 전문과 본문의 30개 조에 개인의 기본적인 자유와 함께 노동권적 권리, 생존권적 권리를 오늘날의 진보적인 국가의 헌법에서 규정하는 인권보장과 같이 자세히 규정하고 있다.[4] 프랑스 파리 샤요 궁(Palais de Chaillot)에서 열린 3번째 회의에서 당시 국제연합 가입국 58개 국가 중 48개 국가가 찬성하여 유엔 총회 결의 217 A (III)로 승인되었다.
    """,
]

/// The rules `readingtime.go` applies: the character or word count, the rounded-up division, and the
/// script check that selects between the two.
@Suite struct ReadingTimeTests {
    // Ported from Miniflux TestEstimateReadingTime.
    @Test func estimateReadingTime() {
        let expected: [String: Int] = [
            "shortenglish": 1,
            "shortchinese": 1,
            "english": 2,
            "chinese": 2,
            "korean": 5,
        ]

        for (language, sample) in samples {
            #expect(ReadingTime.estimate(content: sample, defaultSpeed: 200, cjkSpeed: 500)
                == expected[language],
                "the estimate for the \(language) sample")
        }
    }

    // Ported from Miniflux TestEmptyEstimateReadingTime.
    @Test func emptyEstimateReadingTime() {
        #expect(ReadingTime.estimate(content: "", defaultSpeed: 200, cjkSpeed: 500) == 0,
            "an empty text estimates zero, not a rounded-up zero")
    }

    // Ported from Miniflux TestRepeatedEstimateReadingTime.
    @Test func repeatedEstimateReadingTime() {
        #expect(ReadingTime.estimate(content: String(repeating: "word ", count: 200),
            defaultSpeed: 200, cjkSpeed: 500) == 1,
            "200 words at 200 per minute, with the trailing space, is one rounded-up minute")
    }

    // Ported from Miniflux Test_isCJK.
    @Test func isCJK() {
        let cases: [(name: String, input: String, limit: Int, expected: Bool)] = [
            (name: "latin short", input: "Lorem ipsum dolor sit amet", limit: 100, expected: false),
            (name: "latin long",
                input: "Lorem ipsum dolor sit amet, consectetur adipiscing elit. Fusce fermentum id sem sed commodo. Ut eget mauris eu lectus mollis aliquam.",
                limit: 100, expected: false),
            (name: "cyrillic",
                input: "Съешь ещё этих мягких французских булок, да выпей же чаю",
                limit: 50, expected: false),
            (name: "japanese",
                input: "政盤が力和文ぱのら仕2以第ミ討漢年レ毎開スヤ間度を時深読じどが画気握てぐゆぶ留海え転5航調ヤ運旬クヌロレ探憲御裕こぎびさ。能ど加開ゆぶ軍43地伐2施ヤ実58共験それ合氾み歳熊つごゅま手柴りらし認整ラカ死感は界後えい警立ゃがよト訪奏エシサミ携勝ヘヒコカ軽通年クタ公無せはぐ読階齢間て。",
                limit: 100, expected: true),
            (name: "hangul",
                input: "대통령은 국가의 안위에 관계되는 중대한 교전상태에 있어서 국가를 보위하기 위하여 긴급한 조치가 필요하고 국회의 집회가 불가능한 때에 한하여 법률의 효력을 가지는 명령을 발할 수 있다. 국가는 사회적·경제적 방법으로 근로자의 고용의 증진과 적정임금의 보장에 노력하여야 하며. 국교는 인정되지 아니하며. 법률이 정한 국무위원의 순서로 그 권한을 대행한다.",
                limit: 100, expected: true),
            (name: "mixed but mostly non-CJK",
                input: "Tofu (Japanese: 豆腐, Hepburn: Tōfu; Chinese: 豆腐; pinyin: dòufu; Korean: 두부; RR: dubu)",
                limit: 100, expected: false),
            (name: "mixed but just enough hangul",
                input: "Korean: 국한문 혼용체; Hanja: 國漢文混用體",
                limit: 100, expected: true),
        ]

        for test in cases {
            #expect(ReadingTime.isCJK(test.input, limit: test.limit) == test.expected,
                "isCJK(\(test.input), \(test.limit))")
        }
    }

    /// The port's own cases for the three rules of the loop the original cases cannot fail on: the
    /// count stops at the limit, the letter that reaches the limit is not checked, and only letters
    /// are counted. A patch that dropped the limit, checked the limit letter before stopping, or
    /// counted digits and punctuation as letters answers the other value on one of these.
    @Test func theLimitAndTheLetterRuleDecideTheCount() {
        let fortyLatinThenSixtyHan = String(repeating: "a", count: 40)
            + String(repeating: "漢", count: 60)
        #expect(ReadingTime.isCJK(fortyLatinThenSixtyHan, limit: 50) == false,
            "nine Han letters before the fiftieth letter, which is not more than half of fifty")
        #expect(ReadingTime.isCJK(fortyLatinThenSixtyHan, limit: 100) == true,
            "fifty-nine Han letters before the hundredth, which is more than half")

        #expect(ReadingTime.isCJK("a漢漢", limit: 3) == false,
            "the third letter reaches the limit and is not checked, so one of three is Han")

        #expect(ReadingTime.isCJK("1234567890。漢", limit: 100) == true,
            "digits and punctuation are not letters, so the one letter read is Han")
    }
}
