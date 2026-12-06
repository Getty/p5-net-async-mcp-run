#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use IO::Async::Loop;

use Net::Async::MCP::Run;

my $loop = IO::Async::Loop->new;
my $server = Net::Async::MCP::Run->new( name => 'test-server' );
$loop->add($server);
$server->discover->get;

for my $case ( [ KILL => 9 ], [ TERM => 15 ] ) {
    my ( $name, $num ) = @{$case};
    my $result = $server->call_tool( 'run', { command => 'kill -'.$name.' $$' } )->get;
    my $text = $result->{content}[0]{text};
    like( $text, qr/^Exit code: \Q@{[ 128 + $num ]}\E\n/, 'SIG'.$name.' maps to 128+'.$num );
    is( $result->{isError}, 1, 'SIG'.$name.' sets isError' );
    like( $text, qr/=== ERROR ===\nCommand killed by signal \Q$num\E/, 'SIG'.$name.' named in error section' );
}

my $ok = $server->call_tool( 'run', { command => 'exit 3' } )->get;
like( $ok->{content}[0]{text}, qr/^Exit code: 3\n/, 'plain exit code unchanged' );
unlike( $ok->{content}[0]{text}, qr/killed by signal/, 'no signal text on plain exit' );

done_testing;
