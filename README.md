# Dovecot Docker Image

Docker Image for Dovecot IMAP Server

Set your domain to variable `DOMAIN` and mount `/etc/letsencrypt` from your Let's Encrypt volume to use correctly configured SSL.

## Ports

| Port  | Protocol            | With `PROXY_PROTOCOL=yes` also |
|-------|---------------------|--------------------------------|
| 110   | POP3 with STARTTLS  | 10110                          |
| 143   | IMAP with STARTTLS  | 10143                          |
| 993   | IMAPS               | 10993                          |
| 995   | POP3S               | 10995                          |
| 4190  | ManageSieve         | 14190                          |
| 24    | LMTP, internal      | —                              |
| 12345 | SASL for postfix, internal | —                       |

## PROXY protocol

In Docker Swarm the ingress network replaces the address of every client with an address of its own, so dovecot would log, limit and check every connection as coming from `10.0.0.x`. A HAProxy in front of dovecot keeps the address: it forwards each client port as TCP to the port + 10000 and opens the connection with a PROXY protocol header, version 1 or 2, that names the client.

With `PROXY_PROTOCOL=yes` dovecot opens the five PROXY ports from the table above beside the client ports. A PROXY port accepts a connection only with a PROXY header and only from an address in `PROXY_TRUSTED_NETWORKS`, then takes the client address from the header. A connection without header, or from another address, is closed without a greeting. The client ports stay as they are, without PROXY, for the containers that connect to dovecot directly, such as the webmail.

| Variable                 | Default | Description |
|--------------------------|---------|-------------|
| `PROXY_PROTOCOL`         | `no`    | `yes` opens the PROXY ports 10110, 10143, 10993, 10995 and 14190 beside the client ports. |
| `PROXY_TRUSTED_NETWORKS` | `10.0.0.0/8,172.16.0.0/12,192.168.0.0/16` | Comma-separated IPv4 or IPv6 addresses and CIDR networks from which a PROXY port accepts a header (`haproxy_trusted_networks`). The default covers the private networks Docker and Docker Swarm take their addresses from. |

The HAProxy then forwards with `send-proxy-v2`, for example `server dovecot dovecot:10993 send-proxy-v2` for IMAPS. TLS stays end to end between the mail client and dovecot.

**A PROXY port believes the client address in the header.** Whoever reaches a PROXY port from an address in `PROXY_TRUSTED_NETWORKS` can claim any client address, and with it pass the per-address connection limit and appear as another client in the log. The default list trusts every private network, because the address the HAProxy gets in an overlay network is only known after the deployment. So the PROXY ports stay unpublished: no `ports:` entry and no ingress for them, only the HAProxy reaches them in the overlay network. The image does not `EXPOSE` them, so `docker run -P` does not publish them either. A deployment that knows the network of the HAProxy sets `PROXY_TRUSTED_NETWORKS` to exactly that network.

## Development

```bash
npm test
```

`npm test` builds the image and checks its configuration and start-up (`tests/image-contract.sh`) and the PROXY ports (`tests/proxy-protocol.sh`, alone with `npm run test:proxy`, which needs `python3` and `openssl` on the test host).
