<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="logo/perlier-wordmark-dark.svg">
    <img src="logo/perlier-wordmark-light.svg" alt="perlier" height="96">
  </picture>
</h1>

[![CI](https://github.com/pmb0/perlier/actions/workflows/ci.yml/badge.svg)](https://github.com/pmb0/perlier/actions/workflows/ci.yml)
[![CPAN](https://img.shields.io/cpan/v/Perlier?label=CPAN)](https://metacpan.org/dist/Perlier)
[![Perl](https://img.shields.io/badge/perl-5.26%2B-39457E)](#install)
[![License](https://img.shields.io/cpan/l/Perlier)](LICENSE)

An opinionated code formatter for Perl, in the spirit of
[Prettier](https://prettier.io). However the code was laid out before, the
result is the same: nothing to discuss in code review, no `.perltidyrc` to
agree on. The one exception is Prettier's too: a hash you break after its
opening brace or parenthesis keeps one key per line.

```diff
-my %user=(name=>$u->name,"roles"=>[map {$_->name} $u->roles],
-    active=>$u->last_login>$cutoff);
-if($user{active}){notify($u,"Welcome back")}else{ archive( $u ) }
+my %user = (
+  name => $u->name,
+  roles => [map { $_->name } $u->roles],
+  active => $u->last_login > $cutoff,
+);
+if ($user{active}) {
+  notify($u, 'Welcome back');
+} else {
+  archive($u);
+}
```

perlier never changes what your code does: it writes a file only when it
can prove that the result is the same program. See
[how](#how-perlier-keeps-your-code-working).

## Install

Linux or macOS, perl 5.26+, a C compiler:

```sh
cpanm Perlier
```

## Use

```sh
# format files and directories in place
perlier --write lib t
# list unformatted files, exit 1 if any
perlier --check lib t
# print the formatted file
perlier lib/My/App.pm
# editors: format stdin as that file
perlier --stdin-filepath lib/My/App.pm < code
```

Files are formatted in parallel, one process per CPU core. perlier
remembers which file contents are formatted already, by their digest, in
the user's cache directory (`--cache-location` to move it, `--no-cache` to
turn it off), so unchanged files cost next to nothing, also after a fresh
clone or a branch switch. In a project of 530 files, `--write` takes
1.7 s, and a second `--check` 0.12 s.

`--write` writes nothing until every file is formatted and proven, so a
run that fails halfway leaves no half-formatted project behind. It
overwrites each file in place: links, owner and permissions stay. A
second run changes nothing, which makes `perlier --check` a CI gate.

As with Prettier, `# perlier-ignore` keeps the next statement as written,
and files listed in `.perlierignore` or `.gitignore` are skipped:

```gitignore
# fixtures that tests read as source
t/fixtures/
/t/stacktrace.t
```

## How perlier keeps your code working

perlier reads code with the
[tree-sitter-perl](https://github.com/tree-sitter-perl/tree-sitter-perl)
grammar. But only perl parses Perl completely; any other parser, that
grammar included, can misread it, and a formatter that misreads code
breaks it without a word. So perlier proves every change before it
writes it:

- When the tokens and the syntax tree stay the same, and whitespace
  changed only where perl does not read it, only layout changed.
- Otherwise perlier compiles the original and the result as `perl -c`
  does, and compares their op trees with B::Deparse.

Compiling needs the modules your code uses. `lib` and `t/lib` are on the
path, and so is the directory a module's package name points to:
`Foo/Bar.pm` with `package Foo::Bar` puts `.` there. `-I dir` and
`includePaths` add more. When you set `PERL5LIB` for perlier, add to it
rather than replace it.

A statement perlier cannot prove stays as written, the rest of the file
is formatted, and perlier warns:

```
[warn] lib/My/App.pm:12: left as written: op tree differs
```

That is mostly syntax the grammar does not know, such as a keyword a
module adds. If the file fails even so, it stays as it is, and perlier
says why and exits 2: say, the original does not compile because a module
is missing. An unformatted file is better than a broken one. Regexes,
heredocs and POD are never touched, strings and comments keep their text.
Only a double-quoted string that interpolates nothing gets single quotes,
as Perl::Critic asks: `"abc"` becomes `'abc'`, `"a\n"` and `"$x"` stay.
A hash key that is a plain name loses its quotes: `{"foo" => 1}` becomes
`{ foo => 1 }`. What follows `__END__` or `__DATA__` is your program's
data and stays byte for byte, as do `format` pictures.

## Options

perlier has Prettier's options and no more: each option is one more thing
to argue about, and the point of a formatter is to end that. Where
Prettier decides a layout question, perlier decides it the same way.

perlier reads the options from `.prettierrc`, and from `.perlierrc` for
settings that apply to Perl only:

```yaml
printWidth: 80        # line width
tabWidth: 2           # spaces per indentation level
useTabs: false        # indent with tabs
trailingComma: all    # all or none
bracketSpacing: true  # { a => 1 } or {a => 1}
endOfLine: lf         # lf, crlf or auto
```

These are the defaults. Prettier's `overrides` work too; options for other
languages are ignored. One more is perlier's own: the directories, relative
to the file, where the modules your code uses are, as with `-I`:

```yaml
includePaths: [local/lib/perl5, xt/lib]
```

As in Prettier, `--range-start` and `--range-end` format only the
statements a range touches, for editors: offsets count characters, and
the rest of the file stays byte for byte. Where a range starts, its
indentation stays as written, tabs included; Prettier would convert it
to `useTabs`. Given more than once, as pairs,
they format several ranges in one run. From Perl, it is the `range`
option of `format_source`: `range => [[$start, $end], ...]`.

## Examples

<!-- examples:start -->
### A callback stays on the call's line

written:

```perl
$app->hook( before_dispatch=>sub($c){
  my $user=$c->current_user;
  $c->stash(user=>$user);
  $c->app->log->debug("user ".$user->id)});
```

perlier:

```perl
$app->hook(before_dispatch => sub ($c) {
  my $user = $c->current_user;
  $c->stash(user => $user);
  $c->app->log->debug('user ' . $user->id);
});
```

### No column alignment: a new key does not touch the other lines

written:

```perl
my %config = (
    host            => 'localhost',
    port            => 5432,
    max_connections => 20,
    timeout         => $ENV{DB_TIMEOUT} // 30,
);
my $user    = $users->find($id)                    // return;
my $orders  = $user->orders->search({ open => 1 }) // [];
```

perlier:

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

### Nested calls break from the outside in, with trailing commas

written:

```perl
my $mail = Email::Simple->create(header=>[To=>$user->email,
    From=>'shop@example.com', Subject=>"Order $order_id"],
    body=>$text);
```

perlier:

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

### Chained ternaries indent each level, as in Prettier

written:

```perl
my $label = $stock==0 ? 'sold out' : $stock<5 ? 'only a few left'
    : $stock<50 ? 'in stock' : 'plenty';
```

perlier:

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

### Blocks are always broken, long conditions break inside the parentheses

written:

```perl
if($order->is_paid){$order->ship}
elsif ($order->is_pending && $order->created_at < $yesterday
       && !$order->customer->is_vip)
{
    $order->cancel;
}
else { return }
```

perlier:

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

### Named subs are always broken, short anonymous ones may stay on one line

written:

```perl
sub name($self){return $self->{name}}
my @adults = grep {$_->age>=18}
    @people;
```

perlier:

```perl
sub name($self) {
  return $self->{name};
}
my @adults = grep { $_->age >= 18 } @people;
```

### Long boolean and // chains break after each operator

written:

```perl
return 1 if $user->is_admin
  || $post->author_id == $user->id && !$post->is_locked
  || $user->has_role('moderator');
```

perlier:

```perl
return 1
  if $user->is_admin ||
    $post->author_id == $user->id && !$post->is_locked ||
    $user->has_role('moderator');
```

### Comments and blank lines stay where they are

written:

```perl
my @plugins = (
    'Auth',      # must come first
    'Session',


    # optional
    'Cache', 'Metrics',
);
```

perlier:

```perl
my @plugins = (
  'Auth', # must come first
  'Session',

  # optional
  'Cache',
  'Metrics',
);
```

### map / grep / sort pipelines get one stage per line

written:

```perl
my @names = map { $_->name }
    sort { $a->last_login <=> $b->last_login }
    grep { $_->is_active && !$_->is_bot } $team->members;
```

perlier:

```perl
my @names = map { $_->name }
  sort { $a->last_login <=> $b->last_login }
  grep { $_->is_active && !$_->is_bot }
  $team->members;
```

### A hash broken after its opening parenthesis keeps one key per line, as in Prettier

written:

```perl
my %defaults = (
  color => 'blue', size => 'M');
my %short = (color => 'blue',
  size => 'M');
```

perlier:

```perl
my %defaults = (
  color => 'blue',
  size => 'M',
);
my %short = (color => 'blue', size => 'M');
```

<!-- examples:end -->

## Why not perltidy?

perltidy has formatted Perl for more than 25 years. perlier is not a
better perltidy, it aims elsewhere:

- **One layout, few options.** perltidy has more than 400 options, with
  names such as `-kgb`, `-wtc` or `-xci`, and follows the input in many
  places, so the same code written two ways stays two ways. perlier makes
  it one, with Prettier's seven options under Prettier's names.
- **Switch once.** Format the whole project in one commit and list it in
  `.git-blame-ignore-revs` (`git config blame.ignoreRevsFile
  .git-blame-ignore-revs`; GitHub reads it too): blame skips it, and no
  option has to keep the old style alive.
- **Prettier's layout.** Calls hug their last argument, blocks are
  always broken, nothing is aligned. About 20 perltidy options get
  close, but callbacks, ternaries and one-line blocks stay perltidy's.
- **Checked, not trusted.** perltidy does not check its result; its
  documentation shows options that turn valid code into a syntax error.
  perlier [proves every change](#how-perlier-keeps-your-code-working)
  before it writes it.

<details>
<summary>The same code, written two ways</summary>

<!-- perltidy:start -->
written:

```perl
if ($user->is_active) { notify($user, "Welcome") }
my $order = $shop->order(user => $user, items => \@items);
```

perltidy:

```perl
if ( $user->is_active ) { notify( $user, "Welcome" ) }
my $order = $shop->order( user => $user, items => \@items );
```

written:

```perl
if ($user->is_active) {
    notify($user, "Welcome");
}
my $order = $shop->order(
    user  => $user,
    items => \@items,
);
```

perltidy:

```perl
if ( $user->is_active ) {
    notify( $user, "Welcome" );
}
my $order = $shop->order(
    user  => $user,
    items => \@items,
);
```

perlier, for both:

```perl
if ($user->is_active) {
  notify($user, 'Welcome');
}
my $order = $shop->order(user => $user, items => \@items);
```

<!-- perltidy:end -->

</details>

## In CI and editors

In CI, `perlier --check` fails the job when a file is not formatted. Keep
perlier's cache between runs, and unchanged files cost next to nothing.

<details>
<summary>GitHub Actions</summary>

```yaml
- run: cpanm --notest Perlier
- uses: actions/cache@v4
  with:
    path: ~/.cache/perlier
    key: perlier-${{ github.sha }}
    restore-keys: perlier-
- run: perlier --check lib t
```

`~/.cache/perlier` is where Linux runners keep it.

</details>

<details>
<summary>GitLab CI</summary>

```yaml
perlier:
  image: perl:5.40
  cache:
    key: perlier
    paths: [.perlier-cache/]
  script:
    - cpanm --notest Perlier
    - perlier --check --cache-location .perlier-cache lib t
```

GitLab caches only paths inside the project, hence `--cache-location`.

</details>

Editors pipe the buffer through `perlier --stdin-filepath PATH`, which
formats it with the options and ignore files of PATH.

<details>
<summary>VS Code</summary>

The [perlier extension](https://github.com/pmb0/perlier-vscode) formats on
save, a selection, or with `"editor.formatOnSaveMode": "modifications"`
only the lines you changed. In `settings.json`:

```json
"[perl]": {
  "editor.defaultFormatter": "perlier.perlier",
  "editor.formatOnSave": true
}
```

It uses `perlier.path` if set, else a Carton install in `local/bin`, else
`perlier` on `PATH`.

</details>

<details>
<summary>Neovim</summary>

With [conform.nvim](https://github.com/stevearc/conform.nvim):

```lua
require("conform").setup({
  formatters = {
    perlier = {
      command = "perlier",
      args = { "--stdin-filepath", "$FILENAME" },
    },
  },
  formatters_by_ft = { perl = { "perlier" } },
})
```

</details>

<details>
<summary>Emacs</summary>

With [apheleia](https://github.com/radian-software/apheleia):

```elisp
(push '(perlier . ("perlier" "--stdin-filepath" filepath))
      apheleia-formatters)
(setf (alist-get 'cperl-mode apheleia-mode-alist) 'perlier)
```

</details>

## Adopting perlier

Format everything in one commit and keep it out of `git blame`:

```sh
perlier --write lib t script
git commit -am 'Format with perlier'
git rev-parse HEAD >> .git-blame-ignore-revs
git config blame.ignoreRevsFile .git-blame-ignore-revs
```

Commit `.git-blame-ignore-revs` too; GitHub honours it without the config.

With [pre-commit](https://pre-commit.com), in `.pre-commit-config.yaml`:

```yaml
repos:
  - repo: https://github.com/pmb0/perlier
    rev: 1.2.0
    hooks:
      - id: perlier
```

## From Perl

```perl
use Perlier;

my $perlier = Perlier->for_file($path);
my $result = $perlier->format_source($bytes, $path);
print $result->output if !$result->is_refused;
```

See [Perlier](https://metacpan.org/pod/Perlier) for the details.

## License

Same terms as Perl 5. Includes
[tree-sitter](https://github.com/tree-sitter/tree-sitter) and the generated
sources of [tree-sitter-perl](https://github.com/tree-sitter-perl/tree-sitter-perl)
(both MIT).
