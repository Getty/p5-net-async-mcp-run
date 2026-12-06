#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use IO::Async::Loop;

use Net::Async::MCP::Run;

my $loop = IO::Async::Loop->new;

subtest 'allowed_commands - allowed command succeeds' => sub {
    my $server = Net::Async::MCP::Run->new(
        name             => 'test-server',
        allowed_commands => ['echo'],
    );
    $loop->add($server);

    $server->discover->get;

    my $result = $server->call_tool('run', {
        command => 'echo allowed',
    })->get;

    ok( $result->{content}, 'has content' );
    is( $result->{isError}, 0, 'no error' );
    like( $result->{content}[0]{text}, qr/allowed/, 'output contains allowed text' );
};

subtest 'allowed_commands - disallowed command fails with error' => sub {
    my $server = Net::Async::MCP::Run->new(
        name             => 'test-server',
        allowed_commands => ['echo'],
    );
    $loop->add($server);

    $server->discover->get;

    my $result = $server->call_tool('run', {
        command => 'rm -rf /',
    })->get;

    ok( $result->{content}, 'has content' );
    is( $result->{isError}, 1, 'isError is true' );
    like( $result->{content}[0]{text}, qr/Command not allowed/, 'error message about not allowed' );
};

subtest 'allowed_commands - leading whitespace is ignored' => sub {
    my $server = Net::Async::MCP::Run->new(
        name             => 'test-server',
        allowed_commands => ['echo'],
    );
    $loop->add($server);

    $server->discover->get;

    for my $case (
        [ 'leading space',   ' echo ws-ok' ],
        [ 'leading newline', "\necho ws-ok" ],
        [ 'leading tab',     "\t echo ws-ok" ],
    ) {
        my ( $label, $command ) = @{$case};
        my $result = $server->call_tool('run', { command => $command })->get;
        is( $result->{isError}, 0, $label.': no error' );
        like( $result->{content}[0]{text}, qr/ws-ok/, $label.': command ran' );
    }

    my $result = $server->call_tool('run', { command => "  \n rm -rf /" })->get;
    is( $result->{isError}, 1, 'indented disallowed command still rejected' );
    like( $result->{content}[0]{text}, qr/Command not allowed: rm\b/, 'error names the program' );
};

subtest 'allowed_commands - empty or blank command gives a clear error' => sub {
    my $server = Net::Async::MCP::Run->new(
        name             => 'test-server',
        allowed_commands => ['echo'],
    );
    $loop->add($server);

    $server->discover->get;

    for my $command ( '', '   ', "\n\t" ) {
        my @warnings;
        local $SIG{__WARN__} = sub { push @warnings, @_ };
        my $result = $server->call_tool('run', { command => $command })->get;
        is( $result->{isError}, 1, 'blank command is an error' );
        like( $result->{content}[0]{text}, qr/Empty command/, 'error says the command is empty' );
        is( scalar @warnings, 0, 'no warnings' ) or diag @warnings;
    }
};

subtest 'working_directory - command runs in specified directory' => sub {
    my $server = Net::Async::MCP::Run->new(
        name              => 'test-server',
        working_directory => '/tmp',
    );
    $loop->add($server);

    $server->discover->get;

    my $result = $server->call_tool('run', {
        command => 'pwd',
        working_directory => '/tmp',
    })->get;

    ok( $result->{content}, 'has content' );
    is( $result->{isError}, 0, 'no error' );
    like( $result->{content}[0]{text}, qr|/tmp|, 'pwd shows /tmp' );
};

done_testing;