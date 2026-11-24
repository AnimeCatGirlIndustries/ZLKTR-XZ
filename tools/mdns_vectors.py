# /// script
# dependencies = ["zeroconf==0.136.0"]
# ///
"""Write the mDNS codec's vectors (src/deck/net/mdns.zig) with python-zeroconf, an mDNS
implementation apart from ours.

    uv run tools/mdns_vectors.py src/deck/net/testdata/mdns.txt

Every address is from the range kept for documentation (RFC 5737), no host's.
"""
import sys

from zeroconf import DNSAddress, DNSOutgoing, DNSPointer, DNSQuestion, DNSService, DNSText, const

SERVICE = "_zlktr._tcp.local."
UNIQUE = const._CLASS_IN | const._CLASS_UNIQUE


def txt(*pairs: str) -> bytes:
    out = b""
    for p in pairs:
        b = p.encode()
        out += bytes([len(b)]) + b
    return out


def response(instance: str, host: str, port: int, pairs, address: bytes) -> bytes:
    out = DNSOutgoing(const._FLAGS_QR_RESPONSE | const._FLAGS_AA)
    out.add_answer_at_time(DNSPointer(SERVICE, const._TYPE_PTR, const._CLASS_IN, 4500, instance), 0)
    out.add_answer_at_time(DNSService(instance, const._TYPE_SRV, UNIQUE, 120, 0, 0, port, host), 0)
    out.add_answer_at_time(DNSText(instance, const._TYPE_TXT, UNIQUE, 4500, txt(*pairs)), 0)
    out.add_answer_at_time(DNSAddress(host, const._TYPE_A, UNIQUE, 120, address), 0)
    return out.packets()[0]


def query(name: str, kind: int) -> bytes:
    out = DNSOutgoing(const._FLAGS_QR_QUERY)
    out.add_question(DNSQuestion(name, kind, const._CLASS_IN))
    return out.packets()[0]


CASES = [
    # a query for every zlktr service on the link
    ("query-ptr", query(SERVICE, const._TYPE_PTR)),
    # a desktop answering: its instance, its port, its uid, kind and name, its address
    ("desktop-answer", response("Studio._zlktr._tcp.local.", "studio-mac.local.", 5640,
                                ("uid=fedcba9876543210", "kind=desktop", "name=Studio"), bytes([192, 0, 2, 20]))),
    # the deck's own announcement, as the deck writes it
    ("deck-announce", response("DECK-0123456789abcdef._zlktr._tcp.local.", "deck-0123456789abcdef.local.", 564,
                               ("uid=0123456789abcdef", "kind=deck", "name=DECK"), bytes([192, 0, 2, 30]))),
]

ok = CASES[0][1]
MALFORMED = [
    # cut inside the question
    ("malformed-cut", ok[:-3]),
    # the question's name a pointer to itself
    ("malformed-loop", ok[:12] + bytes([0xC0, 12]) + ok[-4:]),
    # a pointer forward, past the message's end
    ("malformed-forward", ok[:12] + bytes([0xC0, 0xFF]) + ok[-4:]),
]

with open(sys.argv[1], "w") as f:
    f.write("# mDNS messages written by python-zeroconf 0.136.0, apart from the Zig code. Made again by\n")
    f.write("#     uv run tools/mdns_vectors.py src/deck/net/testdata/mdns.txt\n")
    f.write("# and kept in the tree: a few lines of text from a pinned reference, documentation addresses\n")
    f.write("# only, so the build and the tests stay offline. A name starting `malformed` is refused.\n")
    f.write("# name hex\n")
    for name, data in CASES + MALFORMED:
        f.write(f"{name} {data.hex()}\n")
