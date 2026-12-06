#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use IO::Async::Loop;
use Time::HiRes qw( time sleep );

use Net::Async::MCP::Run;

my $loop = IO::Async::Loop->new;

subtest 'timeout - command that times out returns exit code 124' => sub {
    my $server = Net::Async::MCP::Run->new(
        name    => 'test-server',
        timeout => 1,
    );
    $loop->add($server);

    $server->discover->get;

    my $result = $server->call_tool('run', {
        command => 'sleep 10',
        timeout => 1,
    })->get;

    ok( $result->{content}, 'has content' );
    is( $result->{isError}, 1, 'isError is true' );
    like( $result->{content}[0]{text}, qr/124/, 'exit code 124 for timeout' );
};

subtest 'timeout - compound command is bounded and leaves no process' => sub {
    my $server = Net::Async::MCP::Run->new( name => 'test-server' );
    $loop->add($server);
    $server->discover->get;

    # a distinctive duration lets us find leftovers
    my $marker = 'sleep 10.37';
    local $SIG{ALRM} = sub { die "test took too long\n" };
    alarm 15;
    my $start  = time;
    my $result = eval {
        $server->call_tool('run', {
            command => "$marker; echo x",
            timeout => 1,
        })->get;
    };
    my $err     = $@;
    my $elapsed = time - $start;
    alarm 0;

    is( $err, '', 'call returned' );
    cmp_ok( $elapsed, '<', 4, 'returns near the timeout, not after the sleep' )
        or diag "elapsed $elapsed";
    like( $result->{content}[0]{text}, qr/124/, 'exit code 124' );

    sleep 0.3;
    # the [s] keeps pgrep's own shell out of the match
    ( my $pattern = $marker ) =~ s/^s/[s]/;
    my @left = `pgrep -f '$pattern' 2>/dev/null`;
    is( scalar @left, 0, 'no process left behind' ) or do {
        diag @left;
        system 'pkill', '-f', $marker;
    };
};

done_testing;