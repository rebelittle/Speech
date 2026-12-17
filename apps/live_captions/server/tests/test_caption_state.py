# SPDX-License-Identifier: Apache-2.0
import pytest

from caption_state import CaptionState, parse_speaker_index


def _seg(speaker, start, end, words):
    return {"speaker": f"speaker_{speaker}", "start_time": start, "end_time": end, "words": words}


@pytest.mark.unit
def test_groups_segments_by_speaker_in_time_order():
    state = CaptionState(max_speakers=3)
    msg = state.update(
        [
            _seg(1, 2.0, 3.0, "Hi Mom."),
            _seg(0, 0.0, 1.5, "Hello there."),
            _seg(0, 4.0, 5.0, "How are you?"),
        ]
    )
    assert msg == {
        "type": "captions",
        "speakers": [
            {"speaker": 0, "lines": ["Hello there.", "How are you?"], "last_spoke": 5.0},
            {"speaker": 1, "lines": ["Hi Mom."], "last_spoke": 3.0},
        ],
    }


@pytest.mark.unit
def test_returns_none_when_nothing_changed():
    state = CaptionState()
    segs = [_seg(0, 0.0, 1.0, "Hello")]
    assert state.update(segs) is not None
    assert state.update(list(segs)) is None
    assert state.update([_seg(0, 0.0, 1.2, "Hello again")]) is not None


@pytest.mark.unit
def test_keeps_only_recent_lines_and_words():
    state = CaptionState(max_lines=2, max_words=4)
    msg = state.update(
        [
            _seg(0, 0.0, 1.0, "one two three"),
            _seg(0, 2.0, 3.0, "four five six"),
            _seg(0, 4.0, 5.0, "seven eight"),
        ]
    )
    assert msg["speakers"][0]["lines"] == ["five six", "seven eight"]


@pytest.mark.unit
def test_skips_blank_segments():
    state = CaptionState()
    assert state.update([_seg(0, 0.0, 1.0, "  ")]) == {"type": "captions", "speakers": []}


@pytest.mark.unit
def test_rejects_speaker_outside_configured_boxes():
    state = CaptionState(max_speakers=3)
    with pytest.raises(ValueError):
        state.update([_seg(3, 0.0, 1.0, "extra voice")])


@pytest.mark.unit
@pytest.mark.parametrize("label", ["spk0", "speaker_", "speaker_x"])
def test_parse_speaker_index_rejects_bad_labels(label):
    with pytest.raises(ValueError):
        parse_speaker_index(label)
