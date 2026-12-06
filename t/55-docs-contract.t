#!/usr/bin/env perl
use strict;
use warnings;
use Test::More;
use Path::Tiny;

use Net::Async::MCP::Run;

# Validator contract: only a return value that stringifies to exactly '1'
# allows the command.
my %case = (
    '1 allows'        => [ sub { 1 },    '1' ],
    'ok blocks'       => [ sub { 'ok' }, 'ok' ],
    '2 blocks'        => [ sub { 2 },    '2' ],
    'undef blocks'    => [ sub { undef }, 'Command blocked by validator' ],
);

for my $name ( sort keys %case ) {
    my ( $validator, $expect ) = @{ $case{$name} };
    my $server = Net::Async::MCP::Run->new( validator => $validator );
    is( $server->_validate_command( 'ls', '/tmp' ), $expect, $name );
}

# Documentation: the accessors are read-only, so no setter calls in the
# docs, and no initialize method.
my $module = path( $INC{'Net/Async/MCP/Run.pm'} );
my $readme = $module->parent(5)->child('README.md');

my @docs = ( [ 'Run.pm POD', $module ] );
push @docs, [ 'README.md', $readme ] if $readme->is_file;

for my $doc (@docs) {
    my ( $label, $file ) = @$doc;
    my $text = $file->slurp_utf8;
    unlike( $text, qr/->allowed_commands\(\s*\[/, "$label: no allowed_commands setter" );
    unlike( $text, qr/->validator\(\s*sub/,       "$label: no validator setter" );
    unlike( $text, qr/->(?:working_directory|timeout)\(\s*[^\s)]/,
        "$label: no working_directory/timeout setter" );
    unlike( $text, qr/async method initialize/, "$label: no initialize method" );
    unlike( $text, qr/name \(required\)/,       "$label: name is optional" );
}

done_testing;
