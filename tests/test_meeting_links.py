from server.integrations.gcal import _normalize_google_event


def test_normalize_google_event_prefers_conference_video_entry_point() -> None:
    raw = {
        "id": "ev-1",
        "summary": "Design sync",
        "start": {"dateTime": "2026-12-29T15:00:00Z"},
        "end": {"dateTime": "2026-12-29T16:00:00Z"},
        "hangoutLink": "https://meet.google.com/old-link",
        "conferenceData": {
            "entryPoints": [
                {"entryPointType": "phone", "uri": "tel:+15551234567"},
                {"entryPointType": "video", "uri": "https://zoom.us/j/123456789?pwd=abc"},
            ]
        },
    }
    ev = _normalize_google_event(raw, "work")
    assert ev["conferenceUrl"] == "https://zoom.us/j/123456789?pwd=abc"


def test_normalize_google_event_falls_back_to_hangout_link() -> None:
    raw = {
        "id": "ev-2",
        "summary": "Standup",
        "start": {"dateTime": "2026-12-29T15:00:00Z"},
        "end": {"dateTime": "2026-12-29T15:15:00Z"},
        "hangoutLink": "https://meet.google.com/abc-defg-hij",
    }
    ev = _normalize_google_event(raw, "personal")
    assert ev["conferenceUrl"] == "https://meet.google.com/abc-defg-hij"


def test_normalize_google_event_omits_conference_url_when_missing() -> None:
    raw = {
        "id": "ev-3",
        "summary": "Lunch walk",
        "start": {"dateTime": "2026-12-29T12:00:00Z"},
        "end": {"dateTime": "2026-12-29T12:30:00Z"},
        "conferenceData": {
            "entryPoints": [
                {"entryPointType": "more", "uri": "https://example.com/dial-in"},
                {"entryPointType": "video", "uri": "ftp://invalid.example.com/room"},
            ]
        },
    }
    ev = _normalize_google_event(raw, "work")
    assert "conferenceUrl" not in ev
