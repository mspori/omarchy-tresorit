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
Redaction is **default-deny**: every value is replaced unless it is known
CLI wording. What is kept:

- field labels (`Tresorit daemon:`, `Send logs to server:` …);
- status words (`running`, `idle`, `indexing`, `Normal`, `yes`, `-` …),
  numbers, percentages and dates;
- error codes matching `CLI<Letters>`, and error descriptions that exactly
  match a known CLI sentence;
- the CLI's own `--help` lines (listed in the script; the version and usage
  lines are matched by pattern).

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
| any other value (unknown status, label value, file-request cell, relative path …) | `value<n>` |
| columns beyond a command's expected count | `<redacted column>` |
| unknown error code / description / non-`-` trace | `<redacted code>` / `<redacted description>` / `<redacted trace>` |
| any stderr line, any unknown help line | `<redacted line>` |

Before writing, the script checks every cell again: it must be CLI wording or
one of the redacted forms above. It also searches the output for real values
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
- A real value that is identical to CLI wording (a tresor named `idle`) or to
  a word of the redacted forms (`Tresor`, `file`, `value` …) is still
  replaced, but the safety net can't search for it.

Every other folder is **hand-written**. Values marked *assumed* were never
seen from the real CLI.

| folder | commands | what it shows |
|---|---|---|
| `stopped` | status, tresors, transfers, transfers-files | daemon not running. *Assumed:* `status` exits 0 with `Tresorit daemon:	not running` and `-` for the other values; the other commands fail with `CLIDaemonNotRunning`. |
| `signed-out` | status, tresors, transfers, transfers-files | daemon running, `Logged in as:	-`, `Restriction state:	-`; the other commands fail with `CLINotLoggedIn` (*assumed*). |
| `restricted` | status, tresors, transfers, transfers-files | `Restriction state:	Restricted`. The value is a string in the binary, but the real value seen for a restricted account is *assumed*. |
| `syncing` | status, tresors, transfers, transfers-files | files left, `syncing` and `indexing` transfer statuses, `--files` rows with `uploading`/`downloading`. *Assumed:* the progress column format (`42%`, or `-` when unknown) and the `syncing` status word; `indexing` and `idle` are real. |
| `errors` | status, tresors, transfers, transfers-files | transfers with errors > 0 (one idle tresor with 3 errors, one syncing with 1). |
| `duplicates` | status, tresors, transfers, transfers-files | two tresors named `Projects` listed as `Projects (id1)` and `Projects (id2)` (real ids have an unknown format), plus one tresor genuinely named `Notes (draft)`. A suffix is an id only when its base name occurs more than once. *Assumed:* the synced duplicate's folder name `Projects (id1)` (the client's real choice of folder name for duplicates is unknown). |
| `drive-mounted` | status, tresors, transfers, transfers-files | `Drive mount path:	/home/u/TresoritDrive`. |
| `markup-names` | status, tresors, transfers, transfers-files | tresor and file names containing HTML (`<img src=x>`, `<b>Bold</b>`, a link, `&` and quotes). They must be rendered as plain text. |
| `many-tresors` | status, tresors, transfers, transfers-files | 40 tresors, every 4th one synced, mixed owners. |
| `error-codes` | one per code | one error output per CLI code in contracts.md §6, plus `CLITargetUserIsAlreadyTresorMemberInWrongState` (found in the binary). The `CLIInvalidTresorId` description is real; those for `CLICantSyncTresor` and `CLIInvalidTwoFactor` are strings from the binary matched to the code by guess; the others are *assumed*. |
