# perlier

[![CI](https://github.com/pmb0/perlier/actions/workflows/ci.yml/badge.svg)](https://github.com/pmb0/perlier/actions/workflows/ci.yml)

An opinionated code formatter for Perl, in the spirit of
[Prettier](https://prettier.io). No `.perltidyrc` to agree on: one style,
2-space indentation, 80 columns. However the code was laid out before, the
result is the same.

perlier never changes what your code does. It writes a file only after
checking that perl compiles the result to the same program.

## Install

Linux or macOS, perl 5.36+, a C compiler:

```sh
cpanm Perlier
```

## Use

```sh
perlier --write -I lib lib t     # format files and directories in place
perlier --check -I lib lib t     # list unformatted files, exit 1 if any
perlier lib/My/App.pm            # print the formatted file
```

To check the result, perlier compiles your code like `perl -c` does: `-I`
tells it where your modules are. `# perlier-ignore` keeps the next
statement as written. Strings, regexes, heredocs and POD are never touched.
`--width N` changes the line width.

### pre-commit hook

With [pre-commit](https://pre-commit.com), in `.pre-commit-config.yaml`:

```yaml
repos:
  - repo: https://github.com/pmb0/perlier
    rev: 1.0.0
    hooks:
      - id: perlier
        args: [-I, lib]
```

Or as a plain git hook, `.git/hooks/pre-commit` (executable):

```sh
#!/bin/sh
files=$(git diff --cached --name-only --diff-filter=ACM -- '*.pm' '*.pl' '*.t')
[ -z "$files" ] || exec perlier --check -I lib $files
```

## perltidy and perlier side by side

perltidy with its defaults on the left, perlier on the right.

<!-- comparison:start -->
### A callback stays on the call's line

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
$app->hook(
    before_dispatch => sub ($c) {
        my $user = $c->current_user;
        $c->stash( user => $user );
        $c->app->log->debug( "user " . $user->id );
    }
);
```

</td>
<td>

```perl
$app->hook(before_dispatch => sub ($c) {
  my $user = $c->current_user;
  $c->stash(user => $user);
  $c->app->log->debug("user " . $user->id);
});
```

</td>
</tr>
</table>

### No column alignment: a new key does not touch the other lines

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
my %config = (
    host            => 'localhost',
    port            => 5432,
    max_connections => 20,
    timeout         => $ENV{DB_TIMEOUT} // 30,
);
my $user   = $users->find($id)                      // return;
my $orders = $user->orders->search( { open => 1 } ) // [];
```

</td>
<td>

```perl
my %config = (
  host => 'localhost',
  port => 5432,
  max_connections => 20,
  timeout => $ENV{DB_TIMEOUT} // 30,
);
my $user = $users->find($id) // return;
my $orders = $user->orders->search({ open => 1 }) // [];
```

</td>
</tr>
</table>

### Nested calls break from the outside in, with trailing commas

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
my $mail = Email::Simple->create(
    header => [
        To      => $user->email,
        From    => 'shop@example.com',
        Subject => "Order $order_id"
    ],
    body => $text
);
```

</td>
<td>

```perl
my $mail = Email::Simple->create(
  header => [
    To => $user->email,
    From => 'shop@example.com',
    Subject => "Order $order_id",
  ],
  body => $text,
);
```

</td>
</tr>
</table>

### Chained ternaries

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
my $label =
    $stock == 0 ? 'sold out'
  : $stock < 5  ? 'only a few left'
  : $stock < 50 ? 'in stock'
  :               'plenty';
```

</td>
<td>

```perl
my $label =
  $stock == 0
    ? 'sold out'
    : $stock < 5
      ? 'only a few left'
      : $stock < 50
        ? 'in stock'
        : 'plenty';
```

</td>
</tr>
</table>

### Blocks are always broken, long conditions break inside the parentheses

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
if    ( $order->is_paid ) { $order->ship }
elsif ($order->is_pending
    && $order->created_at < $yesterday
    && !$order->customer->is_vip )
{
    $order->cancel;
}
else { return }
```

</td>
<td>

```perl
if ($order->is_paid) {
  $order->ship;
} elsif (
  $order->is_pending &&
  $order->created_at < $yesterday &&
  !$order->customer->is_vip
) {
  $order->cancel;
} else {
  return;
}
```

</td>
</tr>
</table>

### Named subs are always broken, short anonymous ones may stay on one line

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
sub name ($self) { return $self->{name} }
my @adults = grep { $_->age >= 18 } @people;
```

</td>
<td>

```perl
sub name ($self) {
  return $self->{name};
}
my @adults = grep { $_->age >= 18 } @people;
```

</td>
</tr>
</table>

### Long boolean and // chains break after each operator

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
return 1
  if $user->is_admin
  || $post->author_id == $user->id && !$post->is_locked
  || $user->has_role('moderator');
```

</td>
<td>

```perl
return 1
  if $user->is_admin ||
    $post->author_id == $user->id && !$post->is_locked ||
    $user->has_role('moderator');
```

</td>
</tr>
</table>

### Comments and blank lines stay where they are

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
my @plugins = (
    'Auth',    # must come first
    'Session',

    # optional
    'Cache', 'Metrics',
);
```

</td>
<td>

```perl
my @plugins = (
  'Auth', # must come first
  'Session',

  # optional
  'Cache',
  'Metrics',
);
```

</td>
</tr>
</table>

### map / grep / sort pipelines get one stage per line

<table>
<tr><th>perltidy</th><th>perlier</th></tr>
<tr>
<td>

```perl
my @names =
  map  { $_->name }
  sort { $a->last_login <=> $b->last_login }
  grep { $_->is_active && !$_->is_bot } $team->members;
```

</td>
<td>

```perl
my @names = map { $_->name }
  sort { $a->last_login <=> $b->last_login }
  grep { $_->is_active && !$_->is_bot }
  $team->members;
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
