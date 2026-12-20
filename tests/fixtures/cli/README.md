# tresorit-cli fixtures

Porcelain (`-p`) output of `tresorit-cli` (v3.5.1303) for the commands the
helper parses. Each scenario folder holds, per command:

- `<slug>.stdout`: stdout, byte for byte (tab-separated, no headings)
- `<slug>.stderr`: stderr (empty in every capture so far)
- `<slug>.exit`: exit code, then a newline

CLI errors arrive on **stdout** with exit code 1:

```
Error code:	CLIInvalidTresorId
Description:	The specified Tresor doesn't exist
Trace:	-
```

## Command slugs

| slug | command |
|---|---|
| `status` | `tresorit-cli -p status` |
| `tresors` | `tresorit-cli -p tresors` |
| `transfers` | `tresorit-cli -p transfers` |
| `transfers-files` | `tresorit-cli -p transfers --files` |
| `transfers-tresor` | `tresorit-cli -p transfers --tresor <first synced tresor>` |
| `transfers-files-tresor` | `tresorit-cli -p transfers --files --tresor <first synced tresor>` |
| `transfers-tresor-missing` | `tresorit-cli -p transfers --tresor "__no_such_tresor__"` |
| `logging-status` | `tresorit-cli -p logging --status` |
| `proxy-status` | `tresorit-cli -p proxy --status` |
| `file-request-list` | `tresorit-cli -p file-request --list` |
| `help` | `tresorit-cli --help` (exits 1, not 0) |

In `error-codes/` the slug is the error code instead (one file set per code).

## Scenarios

`live/` is real output, captured with `tools/capture-fixtures.sh`.
`live-transferring/` is the same kind of capture, redacted the same way,
taken during the T50 live run while one file was uploading. It is the only
real sample of the `transfers --files` progress column: a bare whole-number
percent (`Tresor 15	file1.mkv	uploading	6` is 6 %; plain output prints `6%`).
Redaction is **default-deny**: every cell is replaced unless it is CLI
wording that its column allows. Output is decoded as UTF-8 with undecodable
bytes replaced, and split into lines on `\n` only (a trailing `\r` is dropped
only when every line has one); a cell with an undecodable byte is never kept.
What is kept, and where:

| kept | only in |
|---|---|
| first-column labels the CLI is known to print (listed per command in the script, from the live capture and the binary: `Tresorit daemon:`, `Logged in as:`, `Domain name:` … for `status`; `Send logs to server:`, `Collect usage metrics:` for `logging --status`; `Use system proxy:`, `Type:`, `Host:`, `Port:`, `Username:`, `Is password set:` for `proxy --status`) | column 1 of `status`, `logging-status`, `proxy-status` |
| status words (`running`, `idle`, `indexing`, `Normal`, `yes`, `-` …) | value columns: the value of a known label, the status column of `transfers` and `transfers --files`, any `file-request --list` cell. Never in a tresor name, path, owner or file name column. |
| bare numbers and percentages | the files-left and errors columns of `transfers`, the progress column of `transfers --files`, the value of `Port:` |
| dates (`2026-12-01`, optionally with a time) | `file-request --list` cells (its column layout is unknown, so a count there is replaced too) |
| error codes in the contracts §6 list (embedded in the script) | the `Error code:` row of an error block |
| error descriptions that exactly match a known CLI sentence | the `Description:` row of an error block |
| `-` | the `Trace:` row of an error block |
| the CLI's own `--help` lines (listed in the script; the version line by pattern, the usage line with the exact command list of v3.5.1303) | `help` |

An output is an error block only if it starts with exactly
`Error code:\t<code>` and `Description:\t<text>` (two cells each); a table row
whose first cell happens to be `Error code:` or `Trace:` is an ordinary row.
A real value that is identical to an allowlisted word (a tresor named `idle`,
an owner `12`, a label value `2026-01-01`) is kept only in the columns that
allow that word; anywhere else it is replaced like any other value.

Everything else is replaced:

| real value | becomes |
|---|---|
| the account email | `user@example.com` |
| any other cell containing an email | `owner<n>@example.com` |
| tresor names (duplicate ids) | `Tresor <n>` (`id<n>`) |
| sync and Drive paths | `/home/u/Tresorit/<redacted name>` if the folder is named after the tresor, otherwise `/home/u/path<n>` |
| file names in `transfers --files` | `file<n>`, plus the extension only if it is on a fixed list of common ones (`.pdf`, `.docx`, `.jpg` …) |
| proxy host / user name | `proxy.example.com` / `proxyuser` |
| links | `https://example.com/link` |
| any other value (unknown status, label value, number or date outside its columns, file-request cell, relative path …) | `value<n>` |
| an unknown first-column label in `status`, `logging --status`, `proxy --status` | `label<n>:` (its value becomes `value<n>`, even a status word) |
| columns beyond a command's expected count | `<redacted column>` |
| unknown error code / description / non-`-` trace | `<redacted code>` / `<redacted description>` / `<redacted trace>` |
| any stderr line, any unknown help line, any row after the `Trace:` row of an error block | `<redacted line>` |

Before writing, the script checks every cell again: it must be CLI wording
allowed in its column or one of the redacted forms above. It also searches the output for real values
(account, home directory, user name, tresor names, paths and their
components, file names), skipping only the allowlisted CLI wording. If any
check fails, it exits 1, writes nothing and doesn't print the value. A
successful run first deletes the folder's old `*.stdout`, `*.stderr` and
`*.exit` files, and leaves other files alone.

### Known limits of the redaction

- Real values shorter than 3 characters (for example a 2-letter tresor name)
  are still replaced, but the safety net doesn't search for them. Searching
  for them would false-match ordinary text.
- The number of tresors, which ones are synced, their order, transfer
  statuses and counts are kept as-is. They show how the account is
  organised, but no names.
- Default-deny loses information on purpose. A new status word, a new error
  sentence or a changed help line shows up as `value<n>` or `<redacted …>`
  until someone adds it to the allowlist in the script, after checking it is
  CLI wording.
- A real value that is identical to CLI wording (a tresor named `idle`, a
  number or a date) or to a word of the redacted forms (`Tresor`, `file`,
  `value` …) is still replaced outside the columns that allow it, but the
  safety net can't search for it.
- The transfers probe tresor is passed as `--tresor <name>` (the CLI rejects
  `--tresor=<name>`); a tresor whose name starts with `-` is never probed.

Every other folder is **hand-written**. Values marked *assumed* were never
seen from the real CLI.

| folder | commands | what it shows |
|---|---|---|
| `stopped` | status, tresors, transfers, transfers-files | paused: no tresorit process at all. `status` is real (T50 live run): it exits 0 with `Tresorit daemon:	unreachable` and `-` for the other values, the same word the CLI uses when the daemon process runs but doesn't answer. *Assumed:* the other commands fail with `CLIDaemonNotRunning`. |
| `signed-out` | status, tresors, transfers, transfers-files | daemon running, `Logged in as:	-`, `Restriction state:	-`; the other commands fail with `CLINotLoggedIn` (*assumed*). |
| `restricted` | status, tresors, transfers, transfers-files | `Restriction state:	Restricted`. The value is a string in the binary, but the real value seen for a restricted account is *assumed*. |
| `syncing` | status, tresors, transfers, transfers-files | files left, `syncing` and `indexing` transfer statuses, `--files` rows with `uploading`/`downloading`. *Assumed:* the progress column format (`42%`, or `-` when unknown) and the `syncing` status word; `indexing` and `idle` are real. |
| `errors` | status, tresors, transfers, transfers-files | transfers with errors > 0 (one idle tresor with 3 errors, one syncing with 1). |
| `duplicates` | status, tresors, transfers, transfers-files | two tresors named `Projects` listed as `Projects (id1)` and `Projects (id2)` (real ids have an unknown format), plus one tresor genuinely named `Notes (draft)`. A suffix is an id only when its base name occurs more than once. *Assumed:* the synced duplicate's folder name `Projects (id1)` (the client's real choice of folder name for duplicates is unknown). |
| `drive-mounted` | status, tresors, transfers, transfers-files | `Drive mount path:	/home/u/TresoritDrive`. |
| `markup-names` | status, tresors, transfers, transfers-files | tresor and file names containing HTML (`<img src=x>`, `<b>Bold</b>`, a link, `&` and quotes). They must be rendered as plain text. |
| `many-tresors` | status, tresors, transfers, transfers-files | 40 tresors, every 4th one synced, mixed owners. |
| `drive-errors` | `drive-mount-no-fuse` | `drive --mount` on a machine without FUSE 2, from the T50 live run (CLI 3.5.1303): exit 2, `UnexpectedError` / `unexpected error` / a trace starting `["AsyncAPILibraryNotFound",…`, and the CLI creates the mount folder first. The wording, exit code and trace are real; the porcelain layout in `.stdout` (tabs, trace on one line) is *assumed*. `.plain.txt` is the plain output as it was reported (labels padded with spaces, the trace wrapped onto a second line; the exact wrap point is reconstructed). Not a fake scenario. |
| `error-codes` | one per code | one error output per CLI code in contracts.md §6, plus `CLITargetUserIsAlreadyTresorMemberInWrongState` (found in the binary). The `CLIInvalidTresorId` description is real; those for `CLICantSyncTresor` and `CLIInvalidTwoFactor` are strings from the binary matched to the code by guess; the others are *assumed*. |
