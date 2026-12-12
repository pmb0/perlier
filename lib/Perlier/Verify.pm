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
#
# Compiling twice in fresh perls costs most of perlier's time. A file whose
# tokens and tree are the same, with whitespace added or removed only where
# perl does not read it (see _spacing_matters), passes without. Anything
# else goes to B::Deparse; `full` (for xt/fast-verify.pl) sends all there.

use File::Spec;
use IPC::Run3 qw(run3);

sub new ($class, %opt) {
  return bless { %opt }, $class;
}

# Undef when equivalent, else a short reason.
sub differences ($self, $text, $out, $bytes, $out_bytes) {
  my $p = $self->{perlier};
  my ($tree_a, $tree_b) = map { $p->parse($_) } $text, $out;
  my $before = _opaque_parts($tree_a->root_node);
  my $after = _opaque_parts($tree_b->root_node);
  return 'new parse errors' if $after->{errors} > $before->{errors};
  for my $kind (qw(comment pod heredoc_content)) {
    return "$kind changed"
      if join("\0", @{$before->{$kind}}) ne join("\0", @{$after->{$kind}});
  }
  return
    if !$self->{full} &&
      !$before->{errors} &&
      _same_tokens($tree_a->root_node, $text, $tree_b->root_node, $out);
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

my %CLOSER = map { $_ => 1 } (')', ']', '}');
# Whitespace changes how perl reads code only around a sign after a word:
# `print $fh -1` prints -1 to $fh, `print $fh - 1` a difference. There perl
# guesses from the spacing on both sides whether a term or an operator
# follows. $i is the gap after leaf $i.
my %SIGN = map { $_ => 1 } qw(- + * & % < ? / .);

sub _spacing_matters ($leaves, $i) {
  my ($left, $right) = @$leaves[$i, $i + 1];
  # Where perl sees one word, as in Encode::KR::2022_KR, the grammar may
  # see several; a space would split it
  return !!1 if $left->[1] =~ /[\w:']\z/ && $right->[1] =~ /\A[\w:']/;
  return !!1 if _word($left) && ($SIGN{$right->[1]} || $right->[1] =~ /\A'/);
  return $i > 0 && _word($leaves->[$i - 1]) && $SIGN{$left->[1]};
}

# A name, of a sub or a variable; text inside quotes is none
sub _word ($leaf) {
  my ($type, $text) = @$leaf;
  return $type !~ /content|string/ && $text =~ /(?<![\w\$])[A-Za-z_]\w*\z/;
}

sub _same_tokens ($root_a, $text_a, $root_b, $text_b) {
  my $was = _tokens($root_a, $text_a);
  my $is = _tokens($root_b, $text_b);
  return !!0 if $was->{shape} ne $is->{shape};
  my $leaves = $was->{leaves};
  for my $i (0 .. $#{$was->{gaps}}) {
    my ($before, $after) = ($was->{gaps}[$i], $is->{gaps}[$i]);
    next if $before eq $after;
    # What lies between besides whitespace must be the same
    return !!0 if $before =~ s/\s+//gr ne $after =~ s/\s+//gr;
    next if ($before =~ /\s/) == ($after =~ /\s/);
    return !!0 if _spacing_matters($leaves, $i);
  }
  return !!1;
}

# The tree as node types and leaf texts, without what formatting may add or
# drop (a trailing comma or semicolon, the list node around one item), and
# what lies between each two leaves
sub _tokens ($root, $text) {
  my (@shape, @leaves, @at);
  my @todo = ($root);
  while (defined(my $n = shift @todo)) {
    if (!ref $n) {
      push @shape, $n; # the end of a node
      next;
    }
    if (!$n->child_count) {
      push @shape, \scalar @leaves;
      push @leaves, [$n->type, $n->text];
      push @at, [$n->start_char, $n->end_char];
      next;
    }
    my $wrapper = $n->type eq 'list_expression';
    push @shape, '(' . $n->type if !$wrapper;
    unshift @todo, $n->child_nodes, $wrapper ? () : ')';
  }
  my %keep = map { $_ => 1 }
    grep {
      !($leaves[$_][1] eq ',' || $leaves[$_][1] eq ';') ||
        ($_ < $#leaves && !$CLOSER{$leaves[$_ + 1][1]})
    }
    0 .. $#leaves;
  my @keep = sort { $a <=> $b } keys %keep;
  my @gaps;
  for my $k (1 .. $#keep) {
    my ($from, $to) = ($at[$keep[$k - 1]][1], $at[$keep[$k]][0]);
    my $gap = substr $text, $from, $to - $from;
    $gap =~ s/[,;]//g if $CLOSER{$leaves[$keep[$k]][1]};
    push @gaps, $gap;
  }
  return {
    shape => join(
      "\x1f",
      map { ref $_ ? ($keep{$$_} ? "=$leaves[$$_][1]" : ()) : $_ } @shape,
    ),
    leaves => [@leaves[@keep]],
    gaps => \@gaps,
  };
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
