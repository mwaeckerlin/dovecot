#!/usr/bin/env python3
"""Test client for the PROXY ports of dovecot.

Connects to HOST:PORT, sends a PROXY protocol header v1 or v2 that carries
the client address given with --client (or no header), optionally starts TLS,
prints every line the server sends, sends --send once a line matches --until,
and ends with one word on its own line:

  CLOSED   the server closed the connection
  TIMEOUT  the server sent nothing for --timeout seconds
  REFUSED  nothing listens on the port

Usage: proxy-client.py HOST PORT {none,v1,v2} [--client IP] [--tls]
                       [--until REGEX] [--send TEXT] [--timeout SECONDS]
"""

import argparse
import ipaddress
import re
import socket
import ssl
import struct
import sys

V2_SIGNATURE = b'\r\n\r\n\x00\r\nQUIT\n'
CLIENT_PORT = 54321


def proxy_header(kind, client, server, port):
    """The PROXY header of the given version for a TCP connection client to server:port."""
    source = ipaddress.ip_address(client)
    target = ipaddress.ip_address(server)
    if source.version != target.version:
        raise ValueError(f'client {client} and server {server} differ in their address family')
    if kind == 'v1':
        family = 'TCP4' if source.version == 4 else 'TCP6'
        return f'PROXY {family} {source} {target} {CLIENT_PORT} {port}\r\n'.encode()
    # version 2, command PROXY; family TCP over IPv4 (0x11) or IPv6 (0x21)
    family = 0x11 if source.version == 4 else 0x21
    addresses = source.packed + target.packed + struct.pack('!HH', CLIENT_PORT, port)
    return V2_SIGNATURE + bytes([0x21, family]) + struct.pack('!H', len(addresses)) + addresses


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('host')
    parser.add_argument('port', type=int)
    parser.add_argument('header', choices=['none', 'v1', 'v2'])
    parser.add_argument('--client', default='203.0.113.7')
    parser.add_argument('--tls', action='store_true')
    parser.add_argument('--until')
    parser.add_argument('--send', default='')
    parser.add_argument('--timeout', type=float, default=10)
    args = parser.parse_args()

    try:
        connection = socket.create_connection((args.host, args.port), timeout=args.timeout)
    except ConnectionRefusedError:
        print('REFUSED')
        return 0
    try:
        if args.header != 'none':
            connection.sendall(proxy_header(args.header, args.client, args.host, args.port))
        if args.tls:
            context = ssl.create_default_context()
            # the test certificate is self-signed
            context.check_hostname = False
            context.verify_mode = ssl.CERT_NONE
            connection = context.wrap_socket(connection, server_hostname=args.host)
        buffer = b''
        sent = False
        while True:
            data = connection.recv(4096)
            if not data:
                break
            buffer += data
            while b'\n' in buffer:
                line, buffer = buffer.split(b'\n', 1)
                text = line.rstrip(b'\r').decode('utf-8', 'replace')
                print(text)
                if not sent and args.until and re.search(args.until, text):
                    connection.sendall(args.send.encode())
                    sent = True
        print('CLOSED')
    except (socket.timeout, TimeoutError):
        print('TIMEOUT')
    except (ConnectionResetError, BrokenPipeError, ssl.SSLEOFError, ssl.SSLZeroReturnError):
        print('CLOSED')
    finally:
        connection.close()
    return 0


if __name__ == '__main__':
    sys.exit(main())
