# Privacy review (LINDDUN PRO)

Which personal data the server handles, where it goes, which privacy threats
follow from that, and what the module, the administrator or NetBird upstream
does about them.

| | |
|---|---|
| Method | [LINDDUN](https://linddun.org/) PRO: data flow diagram, mapping of the threat types to its elements, threat elicitation per element, mitigation |
| Scope | the module and the NetBird combined server it runs (NetBird 0.82.0, NixOS 26.11), with the Caddy part and the optional local PostgreSQL; not the NetBird clients |
| Date | 2026-12-11 |
| Done by | the maintainer, with an AI assistant; statements about NetBird are checked against its source code (tag v0.82.0) unless marked *unverified*; no external review |

The threat types:

| | Type | Question |
|---|---|---|
| **L** | Linking | can data items or actions be linked to the same person? |
| **I** | Identifying | can a person be identified? |
| **Nr** | Non-repudiation | can a person no longer deny an action? |
| **D** | Detecting | can someone learn that a person is involved, from side information? |
| **DD** | Data disclosure | is more data collected, kept or shared than needed? |
| **U** | Unawareness & unintervenability | do people know, and can they act on it (access, correction, erasure)? |
| **Nc** | Non-compliance | does the processing meet the law and policies? |

This is a review of a self-hosted setup. Who is the controller in the sense of
the GDPR, what the legal basis is and how long data is kept are decisions of
the operator; this document is meant as the technical basis for them.

## 1. Data flow diagram

```mermaid
%%{init: {"flowchart": {"wrappingWidth": 400, "htmlLabels": true}}}%%
flowchart LR
    subgraph internet["Internet / LAN (untrusted)"]
        E1(["E1 NetBird client<br/>(user device)"])
        E2(["E2 browser<br/>(dashboard user)"])
    end
    subgraph host["Server host(s), run by the administrator"]
        P1["P1 Caddy<br/>(reverse proxy)"]
        P2["P2 netbird-server<br/>management · signal · relay<br/>STUN · Dex"]
        P3["P3 netbird-server-admin"]
        DS1[("DS1 Caddy access log")]
        DS2[("DS2 database<br/>SQLite or PostgreSQL")]
        DS3[("DS3 journal")]
    end
    E3(["E3 administrator (root)"])
    E4(["E4 external IdP<br/>(optional, e.g. Keycloak)"])
    E5(["E5 metrics.netbird.io<br/>(off by default)"])
    DS4[("DS4 backups")]

    E1 -->|"DF1 HTTPS: login, gRPC, relay"| P1
    E2 -->|"DF2 HTTPS: dashboard, API"| P1
    E1 -->|"DF3 STUN, UDP"| P2
    P1 -->|"DF4 h2c + X-Forwarded-For"| P2
    P1 -->|"DF5 request log"| DS1
    P2 <-->|"DF6 read / write"| DS2
    P2 -->|"DF7 service log"| DS3
    P2 <-->|"DF8 OIDC claims"| E4
    P2 -.->|"DF9 usage statistics"| E5
    E3 --> P3
    P3 <-->|"DF10 admin changes"| DS2
    P3 -->|"DF11 audit line"| DS3
    DS2 -->|"DF12 backup copy"| DS4

    classDef actor fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C
    classDef process fill:#EEEDFE,stroke:#534AB7,color:#26215C
    classDef store fill:#E1F5EE,stroke:#0F6E56,color:#04342C
    classDef optional fill:#EFEFEF,stroke:#5E5E5E,color:#2C2C2C,stroke-dasharray:4 3
    class E1,E2,E3,E4 actor
    class P1,P2,P3 process
    class DS1,DS2,DS3,DS4 store
    class E5 optional
```

Peers send their WireGuard traffic directly to each other; only when that
fails does it go through the relay inside P2 (part of DF1).

## 2. Personal data

| Data | About | Source | Stored in | Protection | Kept |
|---|---|---|---|---|---|
| e-mail address, name | users | IdP or owner setup | DS2 | encrypted with the store key | until the user is deleted, then see T04 |
| local password hash | local users | owner setup, admin command | DS2 (Dex) | bcrypt | until changed |
| connection address, country and city (GeoLite) | peer, so its user | DF1, DF3, DF4 | DS2 | none beyond file and database access | overwritten on change, last value kept |
| host name, OS, kernel, serial number, network addresses, client version | peer | the client at login | DS2 | none beyond file and database access | while the peer exists |
| last login, last seen | peer, user | P2 | DS2 | as above | while the peer exists |
| activity events (who did what, when) | users | P2 | DS2 (events store) | as above | **no automatic expiry** (no deletion in the activity store of 0.82) |
| client address, path, user agent, time of each request | users | DF1, DF2 | DS1 | `Authorization` header redacted | Caddy log rotation |
| service log lines | users, peers (*unverified* which fields at info level) | P2 | DS3 | journal access | journald settings |
| who ran which admin subcommand | administrators | P3 | DS3 | values are not logged | journald settings |
| claims from the IdP (e-mail, name, groups) | users | DF8 | DS2 | as above | as above |
| usage statistics (counts, version, installation ID) | the installation, not persons | P2 | E5 | — | at NetBird; **not sent by default** |
| copies of all of DS2 | all of the above | DF12 | DS4 | the backup tool's encryption | backup retention |

Setup keys and personal access tokens are stored as SHA-256 hashes; signal
messages are end-to-end encrypted between the peers; WireGuard traffic is
encrypted between the peers.

## 3. Mapping

Which threat types were examined for which element (✓). External entities
are examined for U only, as in LINDDUN.

| Element | L | I | Nr | D | DD | U | Nc |
|---|---|---|---|---|---|---|---|
| E1, E2 users | | | | | | ✓ | |
| E4 IdP, E5 statistics | | | | | ✓ | | ✓ |
| P1 Caddy, DF1, DF2 | ✓ | ✓ | | ✓ | ✓ | | |
| P2 netbird-server, DF3, DF4 | ✓ | ✓ | | ✓ | ✓ | | |
| DS1 access log | ✓ | ✓ | | ✓ | ✓ | | ✓ |
| DS2 database | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| DS3 journal, DF11 | | | ✓ | | ✓ | | |
| DS4 backups | | | | | ✓ | | ✓ |
| DF8 OIDC, DF9 statistics | | ✓ | | | ✓ | | |

## 4. Threats

Status: **fixed** (by the module, with a test), **documented** (the module
cannot change it; the administrator decides), **upstream** (behavior of
NetBird), **accepted** (inherent to how NetBird works).

| ID | Type | Element | Threat | Measure | Status |
|---|---|---|---|---|---|
| T01 | L, D | DS2, DF4 | the connection address of each peer, with country and city from GeoLite and the last-seen time, gives a rough location history of the person using it | `NB_DISABLE_GEOLOCATION=true` (in `environment`) turns the GeoLite lookup off; the address itself is still stored. Not the default: location-based posture checks need it | documented, upstream |
| T02 | I | DS2 | clients report host name, serial number and local network addresses; the serial number identifies a device | collected by the client for posture checks; not configurable on the server (*unverified* whether a client option exists) | upstream |
| T03 | Nr, D | DS2 events | the activity log records every user action and keeps it forever; in an employment context this is also a monitoring tool | no retention setting in 0.82; decide who may read it (dashboard roles) and inform users | documented, upstream |
| T04 | U, Nc | DS2 events | after a user is deleted, e-mail and name stay (encrypted) in the activity store so old events stay readable; erasure is incomplete | none in the module; to erase completely, the events of that user would have to be removed by hand (*unverified* procedure) | upstream |
| T05 | DD | DF9, E5 | usage statistics with an installation ID go to NetBird every 12 hours; the receiver also sees the server's address | off by default in the module (`disableAnonymousMetrics = true`) | **fixed** (eval: `anonymousMetricsOffByDefault`) |
| T06 | L, D, DD | DS1 | the Caddy access log records address, path and user agent of every request, so presence and activity of a person can be followed | the API token is not logged (vm-proxy); set a retention (`roll_keep_for`) or mask addresses in the log format | documented (option planned, see ROADMAP) |
| T07 | L, D | DF1, DF3, relay | STUN, signal and relay see which peers talk to each other, when and how much (not the content) | inherent; self-hosting keeps this metadata on your own server | accepted |
| T08 | DD | DS3 | debug logging prints the start of `NB_*` secrets; info-level lines may contain peer addresses (*unverified*) | warning at evaluation for debug level; no secrets in the journal (vm); set journald retention | fixed (secrets), documented |
| T09 | DD, Nc | DS4 | backups contain all of DS2; together with the store key everything is readable | encrypt the backup repository, restrict access, align backup retention with the retention of the live data | documented |
| T10 | I, DD | DF8 | the IdP may send more claims than needed (e.g. all groups, phone number) | in the IdP, send only `openid`, `email`, `profile` and the groups needed; disable "full scope" (Keycloak) | documented (operations.md) |
| T11 | DD | DS2 | peer metadata, addresses and the activity log are not encrypted at rest | database files only readable by the service (0700, peer authentication); disk encryption is the operator's choice | documented |
| T12 | Nr | DS3 | admin commands are attributed to the person who ran them | intended (accountability); only the subcommand is logged, no values (vm) | accepted |
| T13 | U | E1, E2 | users do not know that serial number, location and activity are recorded | tell them; sections 2 and 4 of this document can serve as the basis of a privacy notice | documented |
| T14 | Nc | all | records of processing (GDPR Art. 30), retention periods, possibly a DPIA (Art. 35) for many users or employees | the operator's task; section 2 is the data inventory for it | documented |

## 5. Result

- Fixed in the module: T05 (no statistics by default), the secret parts of T08.
  Earlier security work also covers parts of T06 (token redacted) and T11
  (file and database access).
- The largest remaining privacy topics are upstream: location history (T01),
  device serial numbers (T02), the activity log without expiry (T03) and
  incomplete erasure (T04). They are candidates for issues at NetBird.
- For the operator: decide retention for DS1, DS2 events, DS3 and DS4; inform
  users (T13); keep the IdP claims minimal (T10).

See also the [security review](security-review.md) (STRIDE, OWASP, CWE).
