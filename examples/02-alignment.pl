#: No alignment
#: Aligned `=` and `=>` columns make diffs noisy: one longer key realigns the whole block. perlier never aligns.
my %defaults = (
    dsn             => undef,
    sample_rate     => 1,
    max_breadcrumbs => 100,
    environment     => $ENV{SENTRY_ENVIRONMENT} // 'production',
);
my $id     = $tx->connection                      // return;
my $stream = Mojo::IOLoop->singleton->stream($id) // return;
