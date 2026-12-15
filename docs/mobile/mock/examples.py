"""Static demo responses, with synthetic API level 2 / write examples absent from the recordings."""

import base64
import json
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROUTES = json.loads((HERE / "routes.json").read_text(encoding="utf-8"))
PNG = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
)


def examples():
    # Keep historical 404/422 captures intact. No outgoing requests or real push registration.
    result = {}
    for operation in ROUTES:
        path = HERE / "recorded" / (operation + ".json")
        if path.exists():
            fixture = json.loads(path.read_text(encoding="utf-8"))
            if fixture["status"] < 300:
                result[operation] = fixture["status"], fixture["response"]

    def put(operation, data, status=200, **fields):
        result[operation] = status, {"data": data, **fields}

    meta = result["meta_get"][1]["data"]
    meta.update(apiLevel=2, push={"relay": None}, supportImages={
        "formats": ["image/jpeg", "image/png"], "maxBytes": 8000000, "maxImagesPerReply": 5,
    })
    meta["capabilities"] += [
        "review-notes", "rating-distribution", "usage-read", "anomaly-acknowledge",
        "sales-goal-read", "support-message-paging", "support-apps",
    ]
    result["devices_self_get"][1]["data"]["push"]["relay"] = None
    put("devices_self_push_set", {"endpoint": "https://relay.invalid/test", "signalEndpoint": None, "signalTopics": []})

    review = result["reviews_review_status_set"][1]["data"]
    put("reviews_review_reopen", dict(review, status="new", editVersion=review["editVersion"] + 1))
    put("reviews_review_note_add", {"reviewId": review["id"], "noteId": "36eb9031-9300-4b89-8283-c0e3c9b3966b", "message": "Note added."}, 201)
    put("reviews_draft_delete", {"message": "Draft deleted."})
    result["reviews_approval_approve"] = result["reviews_draft_publish"]

    app = result["apps_app_list"][1]["data"][0]
    app_id = app["id"]
    put("insights_rating_distribution_get", {
        "appId": app_id, "period": 30, "total": 15,
        "ratings": [{"rating": rating, "count": rating} for rating in range(5, 0, -1)],
    })
    signal = result["intelligence_anomaly_list"][1]["data"][0]
    put("intelligence_anomaly_acknowledge", dict(signal, state="acknowledged"))
    put("sales_goal_progress_get", {
        "month": "2026-11", "lastDay": "2026-11-25", "appId": None,
        "amountsWithheld": False, "currency": "EUR", "progress": None, "apps": [],
    })
    base = {"appId": app_id, "configured": True, "range": "30d", "from": "2026-10-27", "to": "2026-11-25"}
    counts = dict(events=88, sessions=44, eventsPerSession=2, activeInstallations=32,
                  newInstallations=12, returningInstallations=20, coverage=1)
    put("usage_app_overview_get", dict(
        base, appName=app["name"], activeInstallations={"d1": 8, "d7": 20, "d30": 32, "d90": 76},
        current=counts, previous=counts, change={key: 0 for key in counts}, partial=False, hasInstallations=True,
    ))
    put("usage_app_versions_get", dict(base, versions=[dict(counts, version="1.0")]))
    put("usage_app_errors_list", dict(base, total=0, errors=[]))

    now = "2026-11-25T10:00:00Z"
    attachment = dict(id="27a60f30-15d8-4bbd-baa9-baf7d13ccfa4", contentType="image/png", bytes=len(PNG), width=1, height=1)
    conversation = dict(id="0aa81361-4d7c-4017-9c75-85978ea52496", appId=app_id, category="question", subject="Export", status="open",
                        assigneeId=None, rating=None, knownIssueId=None, closeMessageOnResolve=False, unread=True,
                        lastMessageAt=now, lastTeamMessageAt=None, userReadAt=None, createdAt=now, updatedAt=now)
    message = dict(id="be6e8205-1182-449b-bfbb-3321212f875b", authorKind="user", authorUserId=None, body="How can I export my data?",
                   internal=False, diagnostics={}, appStateJson=None, attachments=[attachment], createdAt=now)
    put("support_apps_list", [{"appId": app_id, "name": app["name"]}])
    put("support_counts_get", dict(open=1, unread=1, waitingForUser=0, resolved=0))
    result["home_summary_get"][1]["data"]["support"] = {
        "open": 1, "unread": 1,
        "top": [dict(kind="support", id=conversation["id"], appId=app_id,
                     appName=app["name"], preview=message["body"], at=now)],
    }
    detail = dict(conversation, appName=app["name"], installation=None)
    put("support_conversations_list", [dict(detail, preview=message["body"], lastAuthor="user")], nextCursor=None)
    put("support_conversation_get", dict(detail, assignee=None, messages=[message]))
    put("support_conversation_messages_list", [message], nextCursor=None)
    put("support_conversation_read", dict(conversation, unread=False))
    put("support_conversation_status_set", dict(conversation, status="resolved"))
    uid = result["devices_self_get"][1]["data"]["user"]["id"]
    put("support_conversation_assign", dict(conversation, assigneeId=uid))
    for op, internal in [("support_reply_send", False), ("support_note_add", True)]:
        reply = dict(message, id="7c499fea-b1a0-4e1b-afc3-85b22886bb81", authorKind="team", authorUserId=uid,
                     body="Settings → Export", internal=internal, attachments=[])
        put(op, dict(message=reply, conversation=conversation), 201)
    put("support_attachment_upload", dict(id=attachment["id"], contentType="image/png",
                                          size=len(PNG), expiresAt="2026-11-25T10:30:00Z"), 201)
    result["support_attachment_download"] = 200, PNG
    put("support_draft_create", {"text": "You can export your data under Settings."})
    put("support_translate", {"target": "de", "text": "Wie kann ich meine Daten exportieren?"})
    if set(result) != set(ROUTES):
        raise ValueError(f"unmatched mobile operations: {set(result) ^ set(ROUTES)}")
    return result
