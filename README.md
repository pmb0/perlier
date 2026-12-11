# perlier

[![test](https://github.com/pmb0/perlier/actions/workflows/test.yml/badge.svg)](https://github.com/pmb0/perlier/actions/workflows/test.yml)

An opinionated formatter for Perl, in the spirit of Prettier: one style, no
options except the line width, and the same output for the same code no
matter how it was laid out before.

Status: experiment. It formats the perl-sentry-sdk code base (205 files)
with every result verified, but it has not seen much other code yet.

```
perlier [--check | --write] [--width N] [-I dir]... FILE...
```

- default: print the formatted file to stdout
- `--check`: list files that are not formatted, exit 1 if there are any
- `--write`: rewrite the files in place
- `-I dir`: library path, needed to compile the code for verification

A file whose result perlier cannot prove equivalent is left alone (exit 2).

## Rules

- **Prettier wins.** Every layout question is answered the way Prettier
  answers it for JavaScript, or would by analogy. Where Perl has no analogy,
  or Prettier's answer would change what the code means, the owner decides.
- **Same code, same output.** Only blank lines (at most one in a row) and
  comments survive from the input layout. Everything else is decided anew.
- **No options.** Only the width (default 80). The one escape hatch is a
  `# perlier-ignore` comment, which keeps the next statement as written.
- Named subs are always broken over several lines, like a function
  declaration in Prettier. Anonymous subs with one statement may stay on
  one line.
- Quotes stay as written: `'` and `"` mean different things in Perl.
- Heredocs, POD, `__END__`/`__DATA__`, strings, regexes, `qw` lists and
  format pictures are printed as written.
- Dialect: modern Perl (5.30+, signatures), no source filters, no indirect
  object syntax.

## How it works

1. **Parse** with [tree-sitter-perl](https://github.com/tree-sitter-perl/tree-sitter-perl)
   through Text::Treesitter. The syntax tree keeps every token and comment.
2. **Describe** the layout (`lib/Perlier/Formatter.pm`): each node type
   becomes a document of the IR in `lib/Perlier/Doc.pm`, the one Prettier
   uses (after Wadler's "prettier printer"): text, `group`, `indent`,
   `line` (a space or a newline), `softline` (nothing or a newline),
   `hardline`, `if_break`, `line_suffix` (trailing comments),
   `conditional_group` (try layouts in order, e.g. to hug a last argument).
   A rule only says *where* the code may break.
3. **Print** (`lib/Perlier/Printer.pm`): the printer decides per group
   whether it fits flat into the rest of the line; if not, its lines become
   newlines. That is the whole layout algorithm.

Node types without a rule of their own are printed token by token, spaced by
the kinds of the tokens (`$h->{a}`, `- -1`, `my ($x)`, `foo(1)`), never by
the source. `t/node-types.t` checks that every node type of the grammar has a
rule, so a grammar update cannot slip new syntax through unnoticed.

## Safety

perlier refuses (and leaves the file alone) unless all of these hold:

1. The original and the result compile to the same op tree: `B::Deparse -p`
   output of both must be identical. This catches changed precedence,
   swallowed commas, a block turning into a hash and the like.
2. Comments, POD and heredoc bodies are the same, in the same order, and the
   result has no new parse errors.
3. The result is stable: formatting it again changes nothing.

Verification compiles the code like `perl -c`: `BEGIN` blocks and `use` run,
so the modules it uses must be installed (or found with `-I`).

## Tests

- `prove -l t`: formatting rules (`t/format.t`), the printer, node type
  coverage, and the scramble test on `t/data/constructs.pl`.
- `perl xt/scramble.pl`: "same code, same output" over the corpus: every
  file is formatted as written, all on one line where possible, and with
  random whitespace; the results must be identical.
- `perl xt/corpus.pl`: formats and verifies every file in `corpus/`, writes
  `corpus-report.txt` and the results to `corpus-out/`.
- `perl xt/readme.pl`: regenerates the comparison below (`--check` tells
  whether it is out of date).
- Debug aids: `perl xt/tree.pl 'code'` prints the syntax tree,
  `perl xt/why.pl FILE` shows why a file is refused.

## Setup

Needs perl 5.36+ and libtree-sitter (Homebrew: `brew install tree-sitter`).

```
git clone https://github.com/pmb0/perlier.git && cd perlier
cpanm --installdeps .
script/build-grammar        # fetches tree-sitter-perl, builds share/tree-sitter-perl.so
prove -l t
bin/perlier FILE
```

The comparison below also needs perltidy (`perl xt/readme.pl`).

## Known limits

- Code using `__LINE__` is refused as soon as its lines move: `__LINE__ + 1`
  relies on the layout, and perlier cannot tell such uses from harmless ones.
- Long strings and `qw` lists are never broken.
- A statement the grammar cannot parse is kept as written (e.g. `_JITTER *
  (...)`, read as a glob). A heredoc keeps its whole statement as written.
- Comments in some places inside expressions (e.g. between a function name
  and its arguments) keep the statement as written.

## Next

- More corpora: the corpus is one code base, written in one style.
- A dist for CPAN (only with the owner's go-ahead): vendor the generated
  grammar and build it at install, recurse into directories, a
  `.perlierignore`, verification without running code.

## License

Copyright (c) 2026 Philipp Busse. Free software under the same terms as
the Perl 5 programming language system itself: see [LICENSE](LICENSE).
The corpus is taken from perl-sentry-sdk, see [corpus/README.md](corpus/README.md).

## perlier and perltidy

perltidy is a toolbox: hundreds of options, and it builds on the input's line
breaks. perlier makes one choice for everything and ignores the input's
layout. The examples below are regenerated with `perl xt/readme.pl` whenever
perlier changes, so they show what it does today.

<!-- comparison:start -->
_Generated by `perl xt/readme.pl` with perltidy, v20260826 and perlier 0.001 at width 80._

### Last argument hugged

A callback as the last argument stays on the call's line; only its body breaks (Prettier's "last argument expansion").

Input:

```perl
$app->hook(around_dispatch => sub ($next, $c) { my $span = start_span($c); $next->(); $span->finish });
```

perltidy (defaults):

```perl
$app->hook( around_dispatch =>
      sub ( $next, $c ) { my $span = start_span($c); $next->(); $span->finish }
);
```

perltidy (tuned to look like Prettier, see xt/perltidyrc-prettierish):

```perl
$app->hook(around_dispatch =>
    sub ($next, $c) { my $span = start_span($c); $next->(); $span->finish });
```

perlier:

```perl
$app->hook(around_dispatch => sub ($next, $c) {
  my $span = start_span($c);
  $next->();
  $span->finish;
});
```

### No alignment

Aligned `=` and `=>` columns make diffs noisy: one longer key realigns the whole block. perlier never aligns.

Input:

```perl
my %defaults = (
    dsn             => undef,
    sample_rate     => 1,
    max_breadcrumbs => 100,
    environment     => $ENV{SENTRY_ENVIRONMENT} // 'production',
);
my $id     = $tx->connection                      // return;
my $stream = Mojo::IOLoop->singleton->stream($id) // return;
```

perltidy (defaults):

```perl
my %defaults = (
    dsn             => undef,
    sample_rate     => 1,
    max_breadcrumbs => 100,
    environment     => $ENV{SENTRY_ENVIRONMENT} // 'production',
);
my $id     = $tx->connection                      // return;
my $stream = Mojo::IOLoop->singleton->stream($id) // return;
```

perltidy (tuned to look like Prettier, see xt/perltidyrc-prettierish):

```perl
my %defaults = (
  dsn             => undef,
  sample_rate     => 1,
  max_breadcrumbs => 100,
  environment     => $ENV{SENTRY_ENVIRONMENT} // 'production',
);
my $id     = $tx->connection                      // return;
my $stream = Mojo::IOLoop->singleton->stream($id) // return;
```

perlier:

```perl
my %defaults = (
  dsn => undef,
  sample_rate => 1,
  max_breadcrumbs => 100,
  environment => $ENV{SENTRY_ENVIRONMENT} // 'production',
);
my $id = $tx->connection // return;
my $stream = Mojo::IOLoop->singleton->stream($id) // return;
```

### Ternaries

A conditional that does not fit breaks before `?` and `:`.

Input:

```perl
my $status = $response->is_success ? 'ok' : $response->code == 429 ? 'rate_limited' : 'internal_error';
```

perltidy (defaults):

```perl
my $status =
    $response->is_success  ? 'ok'
  : $response->code == 429 ? 'rate_limited'
  :                          'internal_error';
```

perltidy (tuned to look like Prettier, see xt/perltidyrc-prettierish):

```perl
my $status
  = $response->is_success  ? 'ok'
  : $response->code == 429 ? 'rate_limited'
  :                          'internal_error';
```

perlier:

```perl
my $status =
  $response->is_success
    ? 'ok'
    : $response->code == 429
      ? 'rate_limited'
      : 'internal_error';
```

### Nested constructor calls

Arguments break from the outside in, one per line, with trailing commas.

Input:

```perl
my $client = Sentry::Client->new(transport => Sentry::Transport::HTTP->new(dsn => $dsn, timeout => $timeout), options => {%options});
```

perltidy (defaults):

```perl
my $client = Sentry::Client->new(
    transport =>
      Sentry::Transport::HTTP->new( dsn => $dsn, timeout => $timeout ),
    options => {%options}
);
```

perltidy (tuned to look like Prettier, see xt/perltidyrc-prettierish):

```perl
my $client = Sentry::Client->new(
  transport => Sentry::Transport::HTTP->new(dsn => $dsn, timeout => $timeout),
  options   => {%options}
);
```

perlier:

```perl
my $client = Sentry::Client->new(
  transport => Sentry::Transport::HTTP->new(dsn => $dsn, timeout => $timeout),
  options => { %options },
);
```

### Operator chains

A chain of the same operator breaks as one: every operator ends its line.

Input:

```perl
my $name = $options{server_name} // $ENV{SENTRY_SERVER_NAME} // hostname() // 'unknown';
return 1 if $event->{level} eq 'fatal' && !$self->{options}{ignore_fatal} && $self->is_enabled;
```

perltidy (defaults):

```perl
my $name = $options{server_name} // $ENV{SENTRY_SERVER_NAME} // hostname()
  // 'unknown';
return 1
  if $event->{level} eq 'fatal'
  && !$self->{options}{ignore_fatal}
  && $self->is_enabled;
```

perltidy (tuned to look like Prettier, see xt/perltidyrc-prettierish):

```perl
my $name = $options{server_name} // $ENV{SENTRY_SERVER_NAME} // hostname()
  // 'unknown';
return 1
  if $event->{level} eq 'fatal'
  && !$self->{options}{ignore_fatal}
  && $self->is_enabled;
```

perlier:

```perl
my $name =
  $options{server_name} // $ENV{SENTRY_SERVER_NAME} // hostname() // 'unknown';
return 1
  if $event->{level} eq 'fatal' &&
    !$self->{options}{ignore_fatal} &&
    $self->is_enabled;
```

### map / grep chains

Like a method chain: one stage per line when it does not fit.

Input:

```perl
my $bytes = sum0 map { length $_->payload } grep { $_->type eq 'attachment' } $envelope->items->@*;
my %seen = map { $_ => 1 } @names;
```

perltidy (defaults):

```perl
my $bytes = sum0 map { length $_->payload }
  grep { $_->type eq 'attachment' } $envelope->items->@*;
my %seen = map { $_ => 1 } @names;
```

perltidy (tuned to look like Prettier, see xt/perltidyrc-prettierish):

```perl
my $bytes = sum0 map { length $_->payload }
  grep { $_->type eq 'attachment' } $envelope->items->@*;
my %seen = map { $_ => 1 } @names;
```

perlier:

```perl
my $bytes = sum0 map { length $_->payload }
  grep { $_->type eq 'attachment' }
  $envelope->items->@*;
my %seen = map { $_ => 1 } @names;
```

### Method chains

Short chains stay together; long ones put each call on its own line.

Input:

```perl
my $tx = $self->ua->post($url, {'Content-Type' => 'application/json'}, json => $payload)->result;
my $json = $self->ua->get($url)->result->json;
```

perltidy (defaults):

```perl
my $tx = $self->ua->post(
    $url,
    { 'Content-Type' => 'application/json' },
    json => $payload
)->result;
my $json = $self->ua->get($url)->result->json;
```

perltidy (tuned to look like Prettier, see xt/perltidyrc-prettierish):

```perl
my $tx = $self->ua->post(
  $url,
  { 'Content-Type' => 'application/json' },
  json => $payload
)->result;
my $json = $self->ua->get($url)->result->json;
```

perlier:

```perl
my $tx = $self->ua->post(
  $url,
  { 'Content-Type' => 'application/json' },
  json => $payload,
)->result;
my $json = $self->ua->get($url)->result->json;
```

### Named subs

Always broken, like a Prettier function declaration. Anonymous one-statement subs may stay on one line.

Input:

```perl
sub is_enabled ($self) { return !!$self->{dsn} }
has transport => sub { Sentry::Transport::HTTP->new };
```

perltidy (defaults):

```perl
sub is_enabled ($self) { return !!$self->{dsn} }
has transport => sub { Sentry::Transport::HTTP->new };
```

perltidy (tuned to look like Prettier, see xt/perltidyrc-prettierish):

```perl
sub is_enabled ($self) { return !!$self->{dsn} }
has transport => sub { Sentry::Transport::HTTP->new };
```

perlier:

```perl
sub is_enabled ($self) {
  return !!$self->{dsn};
}
has transport => sub { Sentry::Transport::HTTP->new };
```

### if / elsif / else

Blocks always broken, `else` cuddled; a long condition breaks inside its parentheses.

Input:

```perl
if ($level eq 'error') { $self->capture($event) }
elsif ($level eq 'warning' && $self->{options}{capture_warnings} && !$event->{handled}) { $self->breadcrumb($event) }
else { return }
```

perltidy (defaults):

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

perltidy (tuned to look like Prettier, see xt/perltidyrc-prettierish):

```perl
if    ($level eq 'error') { $self->capture($event) }
elsif ($level eq 'warning'
  && $self->{options}{capture_warnings}
  && !$event->{handled}) {
  $self->breadcrumb($event);
}
else {return}
```

perlier:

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

### Comments and blank lines in lists

Comments stay where they are, a blank line between elements stays (at most one).

Input:

```perl
my @integrations = (
    'DieHandler',   # always first
    'Logging',


    # only when loaded
    'DBI', 'LwpUserAgent',
);
```

perltidy (defaults):

```perl
my @integrations = (
    'DieHandler',    # always first
    'Logging',

    # only when loaded
    'DBI', 'LwpUserAgent',
);
```

perltidy (tuned to look like Prettier, see xt/perltidyrc-prettierish):

```perl
my @integrations = (
  'DieHandler',    # always first
  'Logging',

  # only when loaded
  'DBI', 'LwpUserAgent',
);
```

perlier:

```perl
my @integrations = (
  'DieHandler', # always first
  'Logging',

  # only when loaded
  'DBI',
  'LwpUserAgent',
);
```

### Statement modifiers

The modifier moves to the next line when the statement does not fit.

Input:

```perl
return $self->_capture_exception($error, level => 'fatal', handled => 0) unless $self->{options}{disabled};
```

perltidy (defaults):

```perl
return $self->_capture_exception( $error, level => 'fatal', handled => 0 )
  unless $self->{options}{disabled};
```

perltidy (tuned to look like Prettier, see xt/perltidyrc-prettierish):

```perl
return $self->_capture_exception($error, level => 'fatal', handled => 0)
  unless $self->{options}{disabled};
```

perlier:

```perl
return $self->_capture_exception($error, level => 'fatal', handled => 0)
  unless $self->{options}{disabled};
```

### use constant

A hash of constants breaks like any hash.

Input:

```perl
use constant { _HTTP_OK => 200, _HTTP_TOO_MANY_REQUESTS => 429, _HTTP_CONTENT_TOO_LARGE => 413 };
```

perltidy (defaults):

```perl
use constant {
    _HTTP_OK                => 200,
    _HTTP_TOO_MANY_REQUESTS => 429,
    _HTTP_CONTENT_TOO_LARGE => 413
};
```

perltidy (tuned to look like Prettier, see xt/perltidyrc-prettierish):

```perl
use constant {
  _HTTP_OK                => 200,
  _HTTP_TOO_MANY_REQUESTS => 429,
  _HTTP_CONTENT_TOO_LARGE => 413
};
```

perlier:

```perl
use constant {
  _HTTP_OK => 200,
  _HTTP_TOO_MANY_REQUESTS => 429,
  _HTTP_CONTENT_TOO_LARGE => 413,
};
```

<!-- comparison:end -->
