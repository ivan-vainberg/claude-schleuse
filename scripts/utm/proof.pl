use strict;
use warnings;
use IO::Socket::INET;
$SIG{ALRM} = sub { exit 2 };
alarm 8;
my $sock = IO::Socket::INET->new(PeerAddr => 'stun.cloudflare.com', PeerPort => 3478,
                                 Proto => 'udp', Timeout => 5) or exit 1;
my $tx = pack('N3', map { int(rand(0xffffffff)) } 1 .. 3);
$sock->send(pack('nnN', 1, 0, 0x2112a442) . $tx);
$sock->recv(my $reply, 2048);
exit 3 unless length($reply) >= 20 && substr($reply, 0, 2) eq "\x01\x01"
    && substr($reply, 8, 12) eq $tx;
print "UDP STUN OK\n";
