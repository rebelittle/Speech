# SPDX-License-Identifier: Apache-2.0
"""Turns the growing multi-speaker transcript into compact per-speaker caption messages for the iPad app."""

from typing import Any, Dict, List, Optional


class CaptionState:
    """Tracks what each speaker box shows and reports only changes.

    Args:
        max_speakers: Number of speaker boxes the app shows.
        max_lines: Most recent sentences kept per speaker.
        max_words: Most recent words kept per speaker, so a box never overflows.
    """

    def __init__(self, max_speakers: int = 3, max_lines: int = 3, max_words: int = 60):
        if max_speakers < 1:
            raise ValueError(f"max_speakers must be at least 1, got {max_speakers}")
        self.max_speakers = max_speakers
        self.max_lines = max_lines
        self.max_words = max_words
        self._last_sent: Optional[List[Dict[str, Any]]] = None

    def update(self, seglsts: List[Dict[str, Any]]) -> Optional[Dict[str, Any]]:
        """Build a caption message from SegLST segments, or return None when nothing visible changed.

        Args:
            seglsts: Segments with ``speaker`` (``"speaker_<n>"``), ``start_time``, ``end_time`` and ``words``.
        """
        per_speaker: Dict[int, List[Dict[str, Any]]] = {}
        for seg in seglsts:
            speaker = parse_speaker_index(seg["speaker"])
            if speaker >= self.max_speakers:
                raise ValueError(f"Segment speaker {speaker} is outside the {self.max_speakers} configured boxes.")
            if seg["words"].strip():
                per_speaker.setdefault(speaker, []).append(seg)

        speakers = []
        for speaker in sorted(per_speaker):
            segments = sorted(per_speaker[speaker], key=lambda s: s["start_time"])
            speakers.append(
                {
                    "speaker": speaker,
                    "lines": _tail_lines([s["words"].strip() for s in segments], self.max_lines, self.max_words),
                    "last_spoke": round(max(s["end_time"] for s in segments), 2),
                }
            )

        if speakers == self._last_sent:
            return None
        self._last_sent = speakers
        return {"type": "captions", "speakers": speakers}


def parse_speaker_index(label: str) -> int:
    """Return the zero-based index from a ``speaker_<n>`` label."""
    prefix = "speaker_"
    if not label.startswith(prefix) or not label[len(prefix) :].isdigit():
        raise ValueError(f"Unexpected speaker label: {label!r}")
    return int(label[len(prefix) :])


def _tail_lines(lines: List[str], max_lines: int, max_words: int) -> List[str]:
    """Keep the newest lines, trimming the oldest words so the total stays within ``max_words``."""
    kept: List[str] = []
    budget = max_words
    for line in reversed(lines[-max_lines:]):
        words = line.split()
        if len(words) >= budget:
            kept.append(" ".join(words[-budget:]))
            break
        kept.append(line)
        budget -= len(words)
    return list(reversed(kept))
