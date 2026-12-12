# perlier

[![CI](https://github.com/pmb0/perlier/actions/workflows/ci.yml/badge.svg)](https://github.com/pmb0/perlier/actions/workflows/ci.yml)

Prettier for Perl: one style, 2-space indentation, no options but the line
width.

## Install

Linux or macOS, perl 5.36+, a C compiler:

```sh
cpanm Perlier
```

## Use

```sh
perlier --write lib/My/Module.pm   # format in place
perlier --check lib/**/*.pm        # list unformatted files, exit 1 if any
perlier lib/My/Module.pm           # print the result
```

perlier writes a result only if it compiles to the same program as the
original. Otherwise it leaves the file alone and exits 2.

As a git pre-commit hook (`.git/hooks/pre-commit`, executable):

```sh
#!/bin/sh
files=$(git diff --cached --name-only --diff-filter=ACM -- '*.pm' '*.pl' '*.t')
[ -z "$files" ] || exec perlier --check $files
```

With [pre-commit](https://pre-commit.com) (`.pre-commit-config.yaml`):

```yaml
repos:
  - repo: https://github.com/pmb0/perlier
    rev: 1.0.0
    hooks:
      - id: perlier
```

## Effect

<!-- comparison:start -->
### Last argument hugged

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
$app->hook( around_dispatch =>
      sub ( $next, $c ) { my $span = start_span($c); $next->(); $span->finish }
);
```

</td>
<td>

```perl
$app->hook(around_dispatch => sub ($next, $c) {
  my $span = start_span($c);
  $next->();
  $span->finish;
});
```

</td>
</tr>
</table>

### No alignment

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
my %defaults = (
    dsn             => undef,
    sample_rate     => 1,
    max_breadcrumbs => 100,
    environment     => $ENV{APP_ENVIRONMENT} // 'production',
);
my $id     = $tx->connection                      // return;
my $stream = Mojo::IOLoop->singleton->stream($id) // return;
```

</td>
<td>

```perl
my %defaults = (
  dsn => undef,
  sample_rate => 1,
  max_breadcrumbs => 100,
  environment => $ENV{APP_ENVIRONMENT} // 'production',
);
my $id = $tx->connection // return;
my $stream = Mojo::IOLoop->singleton->stream($id) // return;
```

</td>
</tr>
</table>

### Ternaries

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
my $status =
    $response->is_success  ? 'ok'
  : $response->code == 429 ? 'rate_limited'
  :                          'internal_error';
```

</td>
<td>

```perl
my $status =
  $response->is_success
    ? 'ok'
    : $response->code == 429
      ? 'rate_limited'
      : 'internal_error';
```

</td>
</tr>
</table>

### Nested constructor calls

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
my $client = My::Client->new(
    transport => My::Transport::HTTP->new( dsn => $dsn, timeout => $timeout ),
    options   => {%options}
);
```

</td>
<td>

```perl
my $client = My::Client->new(
  transport => My::Transport::HTTP->new(dsn => $dsn, timeout => $timeout),
  options => { %options },
);
```

</td>
</tr>
</table>

### Operator chains

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
my $name = $options{server_name} // $ENV{APP_SERVER_NAME} // hostname()
  // 'unknown';
return 1
  if $event->{level} eq 'fatal'
  && !$self->{options}{ignore_fatal}
  && $self->is_enabled;
```

</td>
<td>

```perl
my $name =
  $options{server_name} // $ENV{APP_SERVER_NAME} // hostname() // 'unknown';
return 1
  if $event->{level} eq 'fatal' &&
    !$self->{options}{ignore_fatal} &&
    $self->is_enabled;
```

</td>
</tr>
</table>

### map / grep chains

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
my $bytes = sum0 map { length $_->payload }
  grep { $_->type eq 'attachment' } $envelope->items->@*;
my %seen = map { $_ => 1 } @names;
```

</td>
<td>

```perl
my $bytes = sum0 map { length $_->payload }
  grep { $_->type eq 'attachment' }
  $envelope->items->@*;
my %seen = map { $_ => 1 } @names;
```

</td>
</tr>
</table>

### Method chains

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
my $tx = $self->ua->post(
    $url,
    { 'Content-Type' => 'application/json' },
    json => $payload
)->result;
my $json = $self->ua->get($url)->result->json;
```

</td>
<td>

```perl
my $tx = $self->ua->post(
  $url,
  { 'Content-Type' => 'application/json' },
  json => $payload,
)->result;
my $json = $self->ua->get($url)->result->json;
```

</td>
</tr>
</table>

### Named subs

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
sub is_enabled ($self) { return !!$self->{dsn} }
has transport => sub { My::Transport::HTTP->new };
```

</td>
<td>

```perl
sub is_enabled ($self) {
  return !!$self->{dsn};
}
has transport => sub { My::Transport::HTTP->new };
```

</td>
</tr>
</table>

### if / elsif / else

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
if    ( $level eq 'error' ) { $self->capture($event) }
elsif ($level eq 'warning'
    && $self->{options}{capture_warnings}
    && !$event->{handled} )
{
    $self->breadcrumb($event);
}
else { return }
```

</td>
<td>

```perl
if ($level eq 'error') {
  $self->capture($event);
} elsif (
  $level eq 'warning' &&
  $self->{options}{capture_warnings} &&
  !$event->{handled}
) {
  $self->breadcrumb($event);
} else {
  return;
}
```

</td>
</tr>
</table>

### Comments and blank lines in lists

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
my @integrations = (
    'DieHandler',    # always first
    'Logging',

    # only when loaded
    'DBI', 'LwpUserAgent',
);
```

</td>
<td>

```perl
my @integrations = (
  'DieHandler', # always first
  'Logging',

  # only when loaded
  'DBI',
  'LwpUserAgent',
);
```

</td>
</tr>
</table>

### Statement modifiers

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
return $self->_capture_exception( $error, level => 'fatal', handled => 0 )
  unless $self->{options}{disabled};
```

</td>
<td>

```perl
return $self->_capture_exception($error, level => 'fatal', handled => 0)
  unless $self->{options}{disabled};
```

</td>
</tr>
</table>

### use constant

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
use constant {
    _HTTP_OK                => 200,
    _HTTP_TOO_MANY_REQUESTS => 429,
    _HTTP_CONTENT_TOO_LARGE => 413
};
```

</td>
<td>

```perl
use constant {
  _HTTP_OK => 200,
  _HTTP_TOO_MANY_REQUESTS => 429,
  _HTTP_CONTENT_TOO_LARGE => 413,
};
```

</td>
</tr>
</table>

### Comments inside expressions

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
return $Carp::CarpInternal{$package}    ## no critic (ProhibitPackageVars)
  || $package eq __PACKAGE__

  # wrappers compiled into the package
  || $package eq 'My::Patcher';
```

</td>
<td>

```perl
return $Carp::CarpInternal{$package} || ## no critic (ProhibitPackageVars)
  $package eq __PACKAGE__ ||
  # wrappers compiled into the package
  $package eq 'My::Patcher';
```

</td>
</tr>
</table>

<!-- comparison:end -->

## License

Same terms as Perl 5. Includes
[tree-sitter](https://github.com/tree-sitter/tree-sitter) and the generated
sources of [tree-sitter-perl](https://github.com/tree-sitter-perl/tree-sitter-perl)
(both MIT).
