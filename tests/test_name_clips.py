"""Unit tests for name-clips. Run with:  python3 -m unittest discover -s tests

Covers the text processing, which is where the subtle bugs live. Reading the
script formats and talking to REAPER are exercised by tests/integration.sh.

The fixtures are lifted verbatim from the real show script "HIT forestilling til
Pantomime teateret 2026" -- the messy spacing, the unclosed parenthesis and the
trailing page number are all genuine.
"""

import importlib.machinery
import importlib.util
import unittest
from pathlib import Path


def load_name_clips():
    path = Path(__file__).resolve().parent.parent / "bin" / "name-clips"
    spec = importlib.util.spec_from_loader(
        "name_clips", importlib.machinery.SourceFileLoader("name_clips", str(path))
    )
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


nc = load_name_clips()


class TestFirstWords(unittest.TestCase):
    def test_short_line_kept_whole(self):
        self.assertEqual(nc.first_words("ja !", 6), "ja !")

    def test_punctuation_does_not_count_as_a_word(self):
        # The user's own example: six words, and the bare en-dash rides along.
        line = ("Chasse Pas de bourre – glissade -glissade –Tang leve `-- Tendu "
                "Depole -sotenu sotenu—og så et grand Jete ..")
        self.assertEqual(nc.first_words(line, 6),
                         "Chasse Pas de bourre – glissade -glissade")

    def test_exactly_at_limit(self):
        self.assertEqual(nc.first_words("en to tre fire fem seks syv", 6),
                         "en to tre fire fem seks")

    def test_digits_count_as_words(self):
        self.assertEqual(nc.first_words("1 2 3 4 5 6 7", 6), "1 2 3 4 5 6")

    def test_empty(self):
        self.assertEqual(nc.first_words("", 6), "")

    def test_custom_limit(self):
        self.assertEqual(nc.first_words("en to tre fire", 2), "en to")


class TestStripDirections(unittest.TestCase):
    def test_removes_parenthetical(self):
        self.assertEqual(nc.strip_directions("ja !   ( Flora løber om bag RK )"), "ja !")

    def test_removes_unclosed_parenthetical(self):
        # Real line: the closing paren is an emoji typo in the source document.
        line = 'jeg hedder Ole , også kaldet ”spøjs ”      ( RK og Flora ser på hinanden'
        self.assertEqual(nc.strip_directions(line), 'jeg hedder Ole , også kaldet ”spøjs ”')

    def test_removes_mid_line_direction(self):
        line = "Ja jeg er et Teaterspøgelse    ( kommer frem ) Jeg er et danse spøgelse .."
        self.assertEqual(nc.strip_directions(line),
                         "Ja jeg er et Teaterspøgelse Jeg er et danse spøgelse ..")

    def test_removes_trailing_page_number(self):
        line = "Ja, men jeg er et hyggeligt spøgelse!         9"
        self.assertEqual(nc.strip_directions(line), "Ja, men jeg er et hyggeligt spøgelse!")

    def test_keeps_inline_numbers(self):
        # A number that is part of the line must survive.
        self.assertEqual(nc.strip_directions("den 31 oktober"), "den 31 oktober")

    def test_collapses_whitespace(self):
        self.assertEqual(nc.strip_directions("a     b\tc"), "a b c")


class TestCuePattern(unittest.TestCase):
    def setUp(self):
        self.pattern = nc.cue_pattern(["Ole", "Spøgelset"])

    def test_plain_cue(self):
        self.assertEqual(self.pattern.match("Ole1: ja !").groups(), ("1", "ja !"))

    def test_space_before_number(self):
        self.assertEqual(self.pattern.match("Ole 7").group(1), "7")

    def test_letter_suffix(self):
        self.assertEqual(self.pattern.match("Ole8B: Chasse").group(1), "8B")

    def test_space_before_colon(self):
        self.assertEqual(self.pattern.match("Ole3 : Daws –").groups(), ("3", "Daws –"))

    def test_alias_matches(self):
        # The real script labels cue 5 "Spøgelset 5" rather than "Ole5".
        self.assertEqual(self.pattern.match("Spøgelset 5 : (Vinker) Daws!").group(1), "5")

    def test_case_insensitive(self):
        self.assertIsNotNone(self.pattern.match("OLE1: hi"))

    def test_ignores_other_characters(self):
        self.assertIsNone(self.pattern.match("Flora : Daws Ole –"))
        self.assertIsNone(self.pattern.match("RK 22: Så har jeg en ide"))

    def test_ignores_mid_line_mention(self):
        # "Ole" inside a sentence must not be read as a cue.
        self.assertIsNone(self.pattern.match("RK18: daws Ole -- ( spøgelset vinker )"))


class TestExtractCues(unittest.TestCase):
    PARAS = [
        "Ole1: ja !",
        "RK 17: Daws– hva`hedder du",
        "Ole 7",
        "Spøgelset 5 : (Vinker) Daws!",
        "Ole8B: Chasse Pas de bourre – glissade -glissade –Tang leve `-- Tendu Depole",
        "Flora : Og du er et spøgelse ?",
    ]

    def setUp(self):
        self.cues = nc.extract_cues(self.PARAS, ["Ole", "Spøgelset"], 6)

    def test_finds_only_the_characters_cues(self):
        self.assertEqual(set(self.cues), {"1", "7", "5", "8B"})

    def test_short_line(self):
        self.assertEqual(self.cues["1"]["short"], "ja !")

    def test_truncated_line(self):
        self.assertEqual(self.cues["8B"]["short"],
                         "Chasse Pas de bourre – glissade -glissade")

    def test_alias_cue_has_direction_stripped(self):
        self.assertEqual(self.cues["5"]["short"], "Daws!")

    def test_textless_cue_is_empty_not_missing(self):
        # Ole 7 exists but has no line; it must be distinguishable from absent.
        self.assertIn("7", self.cues)
        self.assertEqual(self.cues["7"]["short"], "")

    def test_number_normalised_to_upper(self):
        cues = nc.extract_cues(["Ole8b: hi"], ["Ole"], 6)
        self.assertIn("8B", cues)

    def test_no_cues_gives_empty_dict(self):
        self.assertEqual(nc.extract_cues(["Flora: hi"], ["Ole"], 6), {})


class TestSortKey(unittest.TestCase):
    def test_numeric_order_not_lexicographic(self):
        self.assertEqual(sorted(["10", "2", "8B", "1"], key=nc.sort_key),
                         ["1", "2", "8B", "10"])

    def test_letter_suffix_follows_its_number(self):
        self.assertEqual(sorted(["8B", "8", "9"], key=nc.sort_key), ["8", "8B", "9"])


class TestLuaString(unittest.TestCase):
    def test_escapes_quotes(self):
        self.assertEqual(nc.lua_string('a"b'), '"a\\"b"')

    def test_escapes_backslash(self):
        self.assertEqual(nc.lua_string("a\\b"), '"a\\\\b"')

    def test_passes_utf8_through(self):
        self.assertEqual(nc.lua_string("Spøgelse"), '"Spøgelse"')

    def test_backtick_needs_no_escaping(self):
        # Real line: "Johh- det kan jeg da godt..Ka` I"
        self.assertEqual(nc.lua_string("Ka`"), '"Ka`"')


class TestBuildRenameJob(unittest.TestCase):
    def test_includes_desc_header(self):
        job = nc.build_rename_job("Spog Ready", {"1": "Ole1: ja !"}, "Ole")
        self.assertTrue(job.startswith("-- @desc: Name Ole clips from the script"))

    def test_includes_mapping(self):
        job = nc.build_rename_job("Spog Ready", {"8B": "Ole8B: Chasse"}, "Ole")
        self.assertIn('["8B"] = "Ole8B: Chasse"', job)

    def test_guards_against_duplicates(self):
        job = nc.build_rename_job("T", {"1": "x"}, "Ole")
        self.assertIn("duplicate clip names", job)

    def test_track_name_is_escaped(self):
        job = nc.build_rename_job('Odd"Track', {"1": "x"}, "Ole")
        self.assertIn('L.the_track("Odd\\"Track")', job)


if __name__ == "__main__":
    unittest.main()
