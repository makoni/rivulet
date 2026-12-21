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

Set the integration logins with `rivulet integration-credentials`. Create a REST API key with
`rivulet create-api-key`. Keep the prefix in `BASE_URL` and strip it once in the reverse proxy.
Leave off `/reader/api/0` and `/v1` in account settings. The clients add those paths themselves.

**When a root URL is required.** A host-only field or a client that drops the path needs a
dedicated HTTPS host with the API at its root. Check the proxy log for a request such as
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
