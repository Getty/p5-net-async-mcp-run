package Net::Async::MCP::Run;
# ABSTRACT: Async MCP server with command execution

use strict;
use warnings;

use parent 'Net::Async::MCP::Server';

use IO::Async::Loop;
use IO::Async::Process;
use POSIX ();
use IO::Async::Timer::Countdown;
use Future::AsyncAwait;
use Net::Async::MCP::Server::Transport::Stdio;

our $VERSION = '0.002';

=head1 SYNOPSIS

    use IO::Async::Loop;
    use Net::Async::MCP::Run;
    use Net::Async::MCP::Server::Transport::Stdio;

    my $loop = IO::Async::Loop->new;

    my $server = Net::Async::MCP::Run->new(
        name             => 'command-runner',
        allowed_commands => ['ls', 'cat', 'grep'],
        working_directory => '/tmp',
        timeout           => 30,
        compress          => 1,
    );

    $loop->add($server);

    Net::Async::MCP::Server::Transport::Stdio->new(
        server => $server,
    )->handle_requests;

=head1 DESCRIPTION

L<Net::Async::MCP::Run> is an asynchronous MCP server that exposes a C<run> tool
for command execution. Built on L<IO::Async> and L<Future::AsyncAwait>.

Extends L<Net::Async::MCP::Server> with a command execution tool.

=cut

use MCP::Run::Compress;

sub _init {
    my ( $self, $params ) = @_;

    $self->SUPER::_init($params);

    $self->{allowed_commands}   //= [];
    $self->{timeout}            //= 30;
    $self->{compress}           //= 0;
    $self->{_compressor}        = MCP::Run::Compress->new;

    $self->_register_run_tool;
}

sub configure {
    my ( $self, %params ) = @_;

    for my $key (qw( allowed_commands working_directory timeout compress validator name )) {
        $self->{$key} = delete $params{$key} if exists $params{$key};
    }

    $self->SUPER::configure(%params);
}

sub allowed_commands { shift->{allowed_commands} }
sub working_directory { shift->{working_directory} }
sub timeout { shift->{timeout} }
sub compress { shift->{compress} }
sub validator { shift->{validator} }

=head1 ENVIRONMENT

=head2 MCP_RUN_COMPRESS_NO_CO_AUTHORED

When set to a true value, disables the command transformation performed by
L<MCP::Run::Compress> (e.g., Co-Authored-By injection). This allows running
the server without modifying command output for git commit purposes.

    $ENV{MCP_RUN_COMPRESS_NO_CO_AUTHORED} = 1;

=cut

sub _build_capabilities {
    my ( $self ) = @_;
    return { tools => {} };
}

sub _register_run_tool {
    my ( $self ) = @_;
    $self->register_tool(
        name        => 'run',
        description => 'Execute a command and return stdout, stderr, and exit code',
        inputSchema => {
            type       => 'object',
            properties => {
                command => {
                    type        => 'string',
                    description => 'The command to execute',
                },
                working_directory => {
                    type        => 'string',
                    description => 'Working directory',
                },
                timeout => {
                    type        => 'integer',
                    description => 'Timeout in seconds',
                },
                compress => {
                    type        => 'boolean',
                    description => 'Compress output',
                },
            },
            required => ['command'],
        },
        code => sub { $self->_handle_run(@_) },
    );
}

async sub call_tool {
    my ( $self, $name, $arguments ) = @_;

    if ( $name eq 'run' ) {
        return await $self->_handle_run( $name, $arguments );
    }

    die "Unknown tool: $name";
}

async sub _handle_run {
    my ( $self, $tool, $arguments ) = @_;

    my $command = $arguments->{command};
    my $dir     = $arguments->{working_directory} // $self->working_directory;
    my $to      = $arguments->{timeout}    // $self->timeout;
    my $comp    = $arguments->{compress}  // $self->compress;

    # Transform command if compressor has command_transform (e.g., Co-Authored-By)
    if ($self->{_compressor} && !$ENV{MCP_RUN_COMPRESS_NO_CO_AUTHORED}) {
        $command = $self->{_compressor}->transform_command($command);
    }

    my $validation = $self->_validate_command( $command, $dir );
    if ( $validation ne '1' ) {
        return {
            content => [{ type => 'text', text => $validation // 'Command not allowed' }],
            isError => 1,
        };
    }

    my $result = await $self->_execute_command( $command, $dir, $to );

    return $self->_format_result( $result, $comp );
}

sub _validate_command {
    my ( $self, $command, $working_directory ) = @_;

    if ( @{ $self->allowed_commands } > 0 ) {
        my $program = ( split ' ', $command // '' )[0];
        return 'Empty command' unless defined $program;
        my $allowed = 0;
        for my $allowed_cmd ( @{ $self->allowed_commands } ) {
            if ( $program eq $allowed_cmd ) {
                $allowed = 1;
                last;
            }
        }
        unless ($allowed) {
            return "Command not allowed: $program";
        }
    }

    if ( $self->validator ) {
        my $result = $self->validator->( $command, $working_directory );
        return $result if defined $result;
        return 'Command blocked by validator';
    }

    return '1';
}

async sub _execute_command {
    my ( $self, $command, $working_directory, $timeout ) = @_;

    my $timed_out = 0;
    my $exit_code;
    my $signal;
    my $stdout = '';
    my $stderr = '';
    my $done_future = $self->loop->new_future;

    my $full_command = $command;
    if ( defined $working_directory && length $working_directory ) {
        my $escaped = $working_directory;
        $escaped =~ s/'/'\\''/g;
        $full_command = "cd '$escaped' && $command";
    }

    my $process = IO::Async::Process->new(
        code    => sub {
            # own process group, so the timeout can signal the whole tree
            POSIX::setpgid( 0, 0 );
            exec '/bin/sh', '-c', $full_command or POSIX::_exit(127);
        },
        stdout  => {
            via => 'pipe_read',
            on_read => sub {
                my ( $stream, $buffref, $eof ) = @_;
                $stdout .= $$buffref;
                $$buffref = '';
                return 0;
            },
        },
        stderr  => {
            via => 'pipe_read',
            on_read => sub {
                my ( $stream, $buffref, $eof ) = @_;
                $stderr .= $$buffref;
                $$buffref = '';
                return 0;
            },
        },
        on_finish => sub {
            my ( $pid, $status ) = @_;
            $signal    = $status & 127;
            $exit_code = $signal ? 128 + $signal : $status >> 8;
            $done_future->done($exit_code) unless $done_future->is_ready;
        },
    );

    my $grace;
    my $kill_grace = 1;
    my $timer = IO::Async::Timer::Countdown->new(
        delay => $timeout,
        on_expire => sub {
            $timed_out = 1;
            my $pgid = $process->pid;
            CORE::kill( 'TERM', -$pgid );
            $grace->start;
        },
    );

    # grace period over: KILL the group, and give up waiting for pipes
    # that a process outside the group may still hold
    my $stage = 0;
    $grace = IO::Async::Timer::Countdown->new(
        delay     => $kill_grace,
        on_expire => sub {
            if ( !$stage++ ) {
                CORE::kill( 'KILL', -$process->pid );
                $grace->start;
            }
            else {
                $done_future->done(124) unless $done_future->is_ready;
            }
        },
    );

    $self->add_child( $process );
    $self->add_child( $timer );
    $self->add_child( $grace );
    $timer->start;

    await $done_future;

    $timer->stop;
    $grace->stop;
    $self->remove_child( $timer );
    $self->remove_child( $grace );
    $self->remove_child( $process );

    if ( $timed_out ) {
        return {
            command   => $command,
            exit_code => 124,
            stdout    => '',
            stderr    => '',
            error     => "Command timed out after ${timeout}s",
        };
    }

    chomp $stdout;
    chomp $stderr;

    return {
        command   => $command,
        exit_code => $exit_code // 0,
        stdout    => $stdout,
        stderr    => $stderr,
        error     => $signal ? "Command killed by signal $signal" : undef,
    };
}

sub _format_result {
    my ( $self, $result, $compress ) = @_;

    my ( $stdout, $stderr ) = ( $result->{stdout} // '', $result->{stderr} // '' );

    if ( $compress ) {
        ( $stdout, $stderr ) = $self->{_compressor}->compress( $result->{command} // '', $stdout, $stderr );
    }

    my $output = "Exit code: $result->{exit_code}\n\n=== STDOUT ===\n$stdout";
    $output .= "\n\n=== STDERR ===\n$stderr" if length $stderr;

    if ( my $error = $result->{error} ) {
        $output .= "\n\n=== ERROR ===\n$error";
    }

    return {
        content => [{ type => 'text', text => $output }],
        isError => $result->{exit_code} != 0 ? 1 : 0,
    };
}

sub run_stdio {
    my ( $class, %params ) = @_;

    my $server = $class->new(%params);
    my $loop = IO::Async::Loop->new;
    $loop->add($server);

    Net::Async::MCP::Server::Transport::Stdio->new(
        server => $server,
    )->handle_requests;
}

1;

=head1 ATTRIBUTES

=head2 name

The server name exposed via MCP protocol. Optional; defaults to
C<NetAsyncMCPServer>.

=head2 allowed_commands

ArrayRef of command names (first words) that are permitted. Commands not in
this list are rejected with an error result.

    my $server = Net::Async::MCP::Run->new(
        allowed_commands => ['ls', 'cat', 'grep'],
    );

    $server->configure( allowed_commands => ['ls', 'cat'] );

The C<allowed_commands> accessor is read-only; to change the list on an
existing server, pass it to C<configure>.

B<This is a filter, not a sandbox.> Only the first whitespace-separated token
of the command is checked against the list; the full command string is then
executed through C<< /bin/sh -c >>. A permitted first token therefore lets the
rest of the shell line run unrestricted. For example, with C<ls> allowed,
C<< ls; rm -rf / >> passes the check. For real command policy, supply a
L</validator> coderef, which receives the entire command string and can reject
it.

=head2 working_directory

Default working directory for command execution. Can be overridden per-invocation.

=head2 timeout

Default timeout in seconds. Defaults to 30. The command runs in its own
process group; on timeout the group gets C<TERM>, and C<KILL> one second
later, and the call returns with exit code 124 no later than two seconds
after the timeout, even if a process outside the group holds the output
pipes.

=head2 compress

Enable output compression via L<MCP::Run::Compress>.

=head2 validator

Coderef that validates a command before execution.

    my $server = Net::Async::MCP::Run->new(
        validator => sub {
            my ( $cmd, $dir ) = @_;
            return 1 if $cmd =~ /^(?:ls|cat|grep)\b/;
            return 'blocked by policy';
        },
    );

The coderef is called with the command and the working directory. Only a
return value that stringifies to exactly C<1> allows the command. Any other
true value (C<2>, C<ok>) blocks it and is shown to the client as the error
text; C<undef> blocks it with the generic message C<Command blocked by
validator>. The accessor is read-only; set the validator in the constructor
or with C<configure>.

=head1 METHODS

=head2 async method discover()

Performs the C<server/discover> handshake. Returns a Future that resolves to
the server's supported protocol versions, capabilities and cache hints. See
L<Net::Async::MCP::Server/discover>.

=head2 async method list_tools()

Returns ArrayRef containing the 'run' tool definition.

=head2 async method call_tool($name, $arguments)

Executes the specified tool. For 'run' tool:

    my $result = await $server->call_tool('run', {
        command => 'ls -la',
        working_directory => '/tmp',
        timeout => 10,
    });

=head2 method run_stdio(%params)

Class method. Creates a server from C<%params> (the same arguments as
C<new>), adds it to a new L<IO::Async::Loop> and serves newline-delimited
JSON-RPC on standard input and output through
L<Net::Async::MCP::Server::Transport::Stdio> until standard input closes:

    Net::Async::MCP::Run->run_stdio( name => 'my-server' );

=head2 Run tool output

The C<run> tool returns a single C<text> content block. Its text is
assembled from the command's exit code and captured output:

    Exit code: <n>

    === STDOUT ===
    <captured stdout>

    === STDERR ===
    <captured stderr>

The C<=== STDERR ===> section is B<captured and included> whenever the
command wrote anything to standard error; it is omitted when standard error
was empty. C<isError> is true when the exit code is non-zero. A command killed by a signal
reports exit code C<128 + signal> (the shell convention) and an
C<=== ERROR ===> section naming the signal. On timeout the
result carries exit code 124, empty stdout and stderr, and an C<=== ERROR ===>
section.

=head1 PLATFORMS

Linux, the BSDs, macOS, Solaris and Cygwin. Native Windows (C<MSWin32>) is
not supported: L<IO::Async::Process> needs C<fork>, which native Windows does
not have. C<Makefile.PL> reports C<OS unsupported> on it and writes no
Makefile. Cygwin has C<fork> and stays supported.

=head1 SEE ALSO

L<Net::Async::MCP::Server>, L<IO::Async::Notifier>, L<Future::AsyncAwait>.

=cut