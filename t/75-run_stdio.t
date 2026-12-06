#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use IPC::Open3;
use Symbol qw( gensym );
use JSON::MaybeXS qw( decode_json );

# The child loads only Net::Async::MCP::Run, so run_stdio has to bring in
# its own loop and transport.
my @cmd = (
  $^X, ( map { "-I$_" } @INC ), '-MNet::Async::MCP::Run', '-e',
  'Net::Async::MCP::Run->run_stdio( name => q(stdio-test) )',
);

subtest 'run_stdio serves a request on stdin/stdout' => sub {
  my $err = gensym;
  my $pid = open3( my $in, my $out, $err, @cmd );
  my $reply;
  my $timed_out;
  local $SIG{ALRM} = sub { $timed_out = 1; kill 'KILL', $pid };
  alarm 20;
  print {$in} q({"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}).'' . "\n";
  close $in;
  $reply = <$out>;
  my $stderr = do { local $/; <$err> } // '';
  waitpid $pid, 0;
  alarm 0;

  ok !$timed_out, 'child finished after stdin closed';
  unlike $stderr, qr/Can't locate object method/, 'no missing-method error';
  ok defined $reply, 'got a reply line' or diag $stderr;
  my $msg = eval { decode_json( $reply // '' ) } || {};
  is $msg->{id}, 1, 'reply answers the request';
  ok $msg->{result} && !$msg->{error}, 'discover returns a result' or diag $reply;
  is $? >> 8, 0, 'clean exit';
};

done_testing;
