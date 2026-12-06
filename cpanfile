requires 'Future::AsyncAwait';
requires 'IO::Async';
requires 'JSON::MaybeXS';
requires 'MCP::Run', '0.108';
requires 'Net::Async::MCP::Server';
requires 'parent';

on test => sub {
  requires 'Test2::V0';
  requires 'Test::Exception';
};

on develop => sub {
  requires 'Dist::Zilla';
};
