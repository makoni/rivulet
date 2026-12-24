# Clients

## Connecting through a reverse proxy

Use the public address from [the installation guide](install.md). For a server mounted at
`https://example.org/api/rivulet`, these are the starting points.

| Account | Server address | Credentials |
| --- | --- | --- |
| NetNewsWire (FreshRSS), FeedFlow (Miniflux), Capy Reader (Google Reader) | `https://example.org/api/rivulet` | Google Reader integration login |
| Capy Reader (Miniflux REST v1) | `https://example.org/api/rivulet/` | Account password or REST API key |
| NewsFlash (Fever) | `https://example.org/api/rivulet/fever` | Fever integration login |
| Reeder Classic (Fever) | Use the Fever form and check whether the app appends `/fever` | Fever integration login |

For the systemd installation, replace `rivulet` with `sudo rivulet-ctl` in these commands.

- For Google Reader and Fever, run `rivulet integration-credentials` in a terminal.
  Enter the account name and the integration login pairs. Blank fields keep existing
  values. When changing a Fever username, re-enter its password. Protect the printed key.
- For REST, use the account login or, if the app supports it, a
  [separate key](deploy.md#manage-rest-api-keys) from `rivulet create-api-key "Phone"`.
  Resetting the account password leaves integration logins and API keys intact.
- For Fever, subscribe first using `rivulet add` or `rivulet import`. The Fever API
  cannot create subscriptions.

Keep the prefix in `BASE_URL` and strip it once in the reverse proxy.
Leave off `/reader/api/0` and `/v1` in account settings. The clients add those paths themselves.

**When a root URL is required.** A host-only field or a client that drops the path needs a
dedicated HTTPS host with the API at its root. The sample disables access logging. If you have redacted request paths, look for
`/accounts/ClientLogin` instead of `/api/rivulet/accounts/ClientLogin`. The recorded Google
Reader clients accept base URLs in their request code. That alone cannot establish which app
versions preserve a prefix through login and sync. The closed-source Reeder Classic has no
recorded URL builder. See [#130](https://github.com/makoni/rivulet/issues/130) for hands-on
results and outstanding checks.

## Summary

The calling sets in `Tests/RivuletIntegrationTests/CallingSets/` record methods, field names
and request variants from specific client revisions. `ClientSequenceReplayTests` checks these
against the registered routes, checks ordering and replays selected requests over HTTP.
The API suites cover individual response bodies, status codes and writes. `RestV1SyncTests`
exercises one account across all three APIs. See `replayed.txt` for the coverage by call.

| Client | API | Calls recorded | Coverage and exceptions |
| --- | --- | ---: | --- |
| NetNewsWire | Google Reader | 11 | Includes both prefixed hex ID forms |
| FeedFlow | Google Reader | 11 | Includes the catch-all and a rejected folder edit |
| NewsFlash library | Fever | 14 | Includes the default response for links and a valid `with_ids` request |
| Capy Reader | Google Reader and REST v1 | 36 | 11 Google Reader calls, 24 REST routes and one expected 404 |
| Reeder Classic | Fever | — | Closed source, manual checks only |

## Hands-on verification

All five apps were exercised on earlier builds. These checks cover specific workflows.
The [original walkthroughs](https://github.com/makoni/rivulet/blob/7f3c8429e96ba789d91143c91a8f8dcfb906a22f/docs/clients.md#L353)
distinguish actions reported by the tester from requests visible in redacted logs.
A field name alone cannot establish the value sent or the exact state change.

| Client and API | Earlier observations |
| --- | --- |
| NetNewsWire on macOS, Google Reader | Login, subscriptions, tags, content sync, feed and folder edits and item state changes. The walk reached all 11 recorded calls. |
| FeedFlow on a phone, Google Reader | Login, feed and category lists, item sync, adding a feed, read and bookmark actions and folder rename. Folder deletion was outside this walk. |
| NewsFlash, Fever | Groups, feeds, unread and saved IDs, item requests including `with_ids`, item changes and marking a feed read. The capture did not show a group write. |
| Capy Reader on a phone, Google Reader and REST v1 | The Google Reader walk included login, sync, feed edits and folder operations. REST requests included integration status, feed and entry lists, bookmarks and entry updates. |
| Reeder Classic, Fever | Login, groups, feeds, unread and saved IDs, item pages and marking items read, unread and saved. |

Before tagging 0.1.0, repeat the short checks in the
[release checklist](https://github.com/makoni/rivulet/issues/130). The earlier walks leave
four Reeder Classic scenarios unverified (favicons, links, marking a feed read up to a time,
and marking a group read) and two Capy Reader REST scenarios (deleting a category and
confirming exactly one `save_entry` webhook). The checklist tracks current results.

## NetNewsWire

Choose **FreshRSS** under Self-hosted. The [request code at ab5421f5](https://github.com/Ranchero-Software/NetNewsWire/blob/ab5421f533a60b9d2f8efe6254cafda46016d41a/Account/Sources/Account/ReaderAPI/ReaderAPICaller.swift)
reads the plain-text login response. It sends `tag:google.com,2005:reader/item/4d2` to
`stream/items/contents` and the same ID padded to 16 hex digits to `edit-tag`. A short ID
without the prefix is decimal. Creating a folder sends nothing until a feed is moved into it.

## FeedFlow

The [Miniflux option at 75d1c0ee](https://github.com/prof18/feed-flow/blob/75d1c0eea22aac271948b66e8c543287ea1bd4aa/feedSync/greader/src/commonMain/kotlin/com/prof18/feedflow/feedsync/greader/data/GReaderClient.kt)
uses Google Reader. Its reading-list and starred requests under `stream/contents/` reach the
catch-all and receive `[]`, as in Miniflux. A folder deletion sent to `edit-tag` without an add
or remove field returns 500. The app requests up to 15,000 IDs and the server caps pages at
1,000. It refreshes its token on `X-Reader-Google-Bad-Token: true`.

## NewsFlash

The calling set covers the Fever library (0.6.0). NewsFlash needs the `/fever` suffix.
It rejects `null` for empty groups and favicons, so Rivulet returns `[]`. The library's
50-ID guard runs before sending a request and cannot be exercised on the server.
Fever `saved` and `unsaved` both toggle the flag as in Miniflux. Retrying a write can undo it.

## Capy Reader

The [Google Reader client at d936956c](https://github.com/jocmp/capyreader/blob/d936956c114b58053c8cdd058fa0efe5aa403eb0/readerclient/src/main/java/com/jocmp/readerclient/GoogleReader.kt)
uses relative paths. For REST, `changed_after` selects changes strictly after the given Unix
second. See [parity notes](parity.md) for timestamp precision and search ordering.
`POST /v1/entries/{id}/save` returns 202 and starts delivery when a webhook is configured.
Neither server has a route for `GET /v1/categories/{id}`. Rivulet returns 404 and Miniflux 405.
