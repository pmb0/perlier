package Perlier::Verify;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

# Proves (as far as perl itself can tell) that formatting changed nothing
# but layout:
#   1. both versions compile to the same op tree, compared as B::Deparse
#      output with explicit parentheses (-p), so precedence changes show;
#   2. comments, POD and heredoc bodies are the same, in the same order
#      (they are not in the op tree);
#   3. the formatted version parses without new errors.
# Compiling runs BEGIN blocks and `use`, exactly like `perl -c`.

use File::Spec;
use IPC::Run3 qw(run3);

sub new ($class, %opt) {
  return bless { %opt }, $class;
}

# Undef when equivalent, else a short reason.
sub differences ($self, $text, $out, $bytes, $out_bytes) {
  my $p = $self->{perlier};
  my $before = _opaque_parts($p->parse($text)->root_node);
  my $after = _opaque_parts($p->parse($out)->root_node);
  return 'new parse errors' if $after->{errors} > $before->{errors};
  for my $kind (qw(comment pod heredoc_content)) {
    return "$kind changed"
      if join("\0", @{$before->{$kind}}) ne join("\0", @{$after->{$kind}});
  }
  # __LINE__ compiles to the number of its line, which may change: the same
  # constant on both sides compares the rest. Strings and comments are
  # rewritten alike, and compared above as written.
  s/\b__LINE__\b/0/g for $bytes, $out_bytes;
  my ($ok_a, $dep_a) = $self->deparse($bytes);
  if (!$ok_a) {
    my $why = join ' ',
      grep { defined($_) && /\S/ } (split /\n/, $dep_a)[0 .. 2];
    # Which directories perl searched is longer than useful
    $why =~ s/ \(\@INC (?:entries checked|contains):.*?\)(?= at )//;
    return $self->compiles($bytes)
      ? "B::Deparse fails on the original, cannot verify: $why"
      : "original does not compile, cannot verify: $why";
  }
  my ($ok_b, $dep_b) = $self->deparse($out_bytes);
  return 'formatted code does not compile' if !$ok_b;
  return 'op tree differs' if $dep_a ne $dep_b;
  return;
}

sub _opaque_parts ($root) {
  my %parts = (errors => 0, comment => [], pod => [], heredoc_content => []);
  my @todo = ($root);
  while (my $n = shift @todo) {
    my $t = $n->type;
    $parts{errors}++ if $t eq 'ERROR' || $n->is_missing;
    if (exists $parts{$t} && ref $parts{$t}) {
      # Line endings are endOfLine's to choose; deparse checks those that
      # matter, in heredocs
      push @{$parts{$t}}, $n->text =~ s/\r(?=\n|\z)//gr;
      next;
    }
    unshift @todo, $n->child_nodes;
  }
  return \%parts;
}

# run3 waits like system: while perl runs, SIGINT and SIGQUIT are ignored
# here. A ^C kills that perl only, so pass its signal on to ourselves.
sub _run (@args) {
  run3 @args;
  kill $? & 127, $$ if $? & 127;
  return;
}

sub compiles ($self, $bytes) {
  my @cmd = ($^X, (map { "-I$_" } @{$self->{inc}}), '-c', '-');
  _run(\@cmd, \$bytes, \my $out, \my $err);
  return $? == 0;
}

# Both versions are compiled from stdin under one name, so __FILE__ and the
# subs B::Deparse picks by file agree. That name is the file's own path, and
# $0 too, so code that finds its way from there (FindBin, use lib
# dirname(__FILE__)) compiles as when run.
sub deparse ($self, $bytes) {
  # B::Deparse lists stubs in hash order: make it the same for both runs
  local $ENV{PERL_HASH_SEED} = 0;
  local $ENV{PERL_PERTURB_KEYS} = 0;
  my $file = defined $self->{file} ? File::Spec->rel2abs($self->{file}) : undef;
  local $ENV{PERLIER_FILE} = $file // '';
  my $prelude =
    !defined $file
      ? ''
      : 'BEGIN { $0 = $ENV{PERLIER_FILE} }' .
        ($file =~ /["\n]/ ? "\n" : qq{\n#line 1 "$file"\n});
  my @cmd = ($^X, (map { "-I$_" } @{$self->{inc}}), '-MO=Deparse,-p', '-');
  _run(\@cmd, \"$prelude$bytes", \my $dep, \my $err);
  return (!!0, $err =~ /\S/ ? $err : "perl exited with status @{[$? >> 8]}")
    if $?;
  # `use re 'debug'` keeps the address of its regex engine in %^H
  $dep =~ s/(\$\^H\{'regcomp'\} = )'\d+'/$1'ADDRESS'/g;
  return (!!1, $dep);
}

1;
