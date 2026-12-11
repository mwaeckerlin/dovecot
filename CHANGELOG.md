# Changelog

- 2026-12-11 **1.11.3**
    - `PROXY_PROTOCOL=yes` opens the PROXY ports 10110, 10143, 10993, 10995 and 14190 beside the client ports 110, 143, 993, 995 and 4190. They accept a PROXY header v1 or v2 from `PROXY_TRUSTED_NETWORKS` (default `10.0.0.0/8,172.16.0.0/12,192.168.0.0/16`), so behind a HAProxy in Docker Swarm dovecot logs and limits the address of the client instead of an ingress address. A connection without header or from another address is closed without a greeting. The client ports stay without PROXY, and with the default `PROXY_PROTOCOL=no` no PROXY port is open. A value of either variable that is not `yes`/`no` or a list of addresses and networks refuses the start.
    - `tests/proxy-protocol.sh` connects with both header versions to every PROXY port, without header, from an untrusted network and to the unchanged client ports, reads the client address in the log, and starts the image with malformed values.

- 2026-10-29 **1.11.2**
    - `npm test` builds the image of this line before it measures it: all three lines build into the same tag, so a contract run without its own build measured whichever line was built last.
    - Sieve filters take effect again. The home of a mail user held his scripts in the root of his maildir, so Dovecot took the active script `.dovecot.sieve` for a mailbox, failed to open it and aborted every delivery that a rule touched. The message then reached INBOX through the implicit keep and no rule of the script took effect, which looks exactly like one single filter being broken. The home now lies under `/var/mail/domains/.sieve/<domain>/<localpart>`, inside the same volume and outside the mailbox namespace, and the start moves what an older image left in the maildir root, so no user loses a filter.
    - A webmail that showed a folder named `dovecot` with a subfolder `sieve` loses it with the same change: that entry was the script file.

- 2026-10-23 **1.11.1**
    - The version line 1 is built and published again as `mwaeckerlin/dovecot:1`, on every push to this branch and every week with the run on master, so it gets the security fixes of its base image
    - A test checks the image: the configuration is valid, the mailboxes stay in the `<domain>/<localpart>` layout, and a started container takes the certificate and the database settings and answers on IMAP, POP3, LMTP, ManageSieve and the SASL port of postfix
