package Perlier::Format::Statements;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

# Statement lists and blocks: one statement per line, comments and POD
# among them, and the statements kept as written (heredocs, parse errors,
# perlier-ignore, those the caller names). A role of Perlier::Formatter:
# its methods are the formatter's.

use Exporter 'import';
our @EXPORT_OK = qw(heredoc_positions);

use Perlier::Doc qw(:all);
use Perlier::Format::Node qw(key kids is_tok last_row written lines);
use Perlier::Format::Literal qw(%VERBATIM);

my %PRINTER;

# Original text of a node (or of a range of nodes). Re-indented when no
# multi-line literal lies within, else kept byte for byte.
sub verbatim($self, $first, $last = $first, $reason = 'verbatim') {
  my $text = written(
    $self->{src},
    $first,
    $last,
    keep_space => $reason eq 'pod',
  );
  push @{$self->{verbatim}}, [$reason, lines($self->{src}, $first, $last)];
  return $text if $text !~ /\n/;
  my $multiline_literal = !!0;
  for my $node ($first == $last ? ($first) : ($first->parent)) {
    $multiline_literal = 1 if _has_multiline_literal($node, $first, $last);
  }
  # Kept for failing formatted: its literals may be what the grammar misread
  return $text if $multiline_literal || $reason eq 'left as written';

  my @lines = split /\n/, $text, -1;
  my $col = $first->start_column;
  for my $l (@lines[1 .. $#lines]) {
    my ($lead) = $l =~ /^( *)/;
    my $cut = length $lead < $col ? length $lead : $col;
    $l = substr $l, $cut;
  }
  return join_docs(hardline(), @lines);
}

# A `# perlier-ignore` comment: the next statement stays as written, also
# with other comments between them
sub is_ignore($node) {
  return $node->type eq 'comment' && $node->text =~ /^#\s*perlier-ignore\b/;
}

sub _has_multiline_literal($node, $first, $last) {
  my @todo = ($node);
  while (my $n = shift @todo) {
    next
      if $n->end_char <= $first->start_char ||
        $n->start_char >= $last->end_char;
    my $t = $n->type;
    return !!1
      if ($VERBATIM{$t} || $t =~ /string|regexp|heredoc|pod/) &&
        $t ne 'comment' &&
        $n->start_row != $n->end_row;
    push @todo, $n->child_nodes;
  }
  return !!0;
}

# Where heredoc tokens and bodies start, in order: counted per statement by
# range, not by walking each statement's subtree again
sub heredoc_positions($root) {
  my %at = (tokens => [], bodies => []);
  my @todo = ($root);
  while (my $x = shift @todo) {
    my $t = $x->type;
    push @{$at{tokens}}, $x->start_char
      if $t eq 'heredoc_token' || $t eq 'command_heredoc_token';
    push @{$at{bodies}}, $x->start_char if $t eq 'heredoc_content';
    unshift @todo, $x->child_nodes;
  }
  return \%at;
}

sub _holds_own_body($stmt) {
  my @todo = $stmt->child_nodes;
  while (my $x = shift @todo) {
    return !!1 if $x->type eq 'heredoc_content';
    # A block's bodies belong to its statements
    push @todo, $x->child_nodes if $x->type !~ /^(?:block|indirect_object)$/;
  }
  return !!0;
}

sub _heredoc_balance($self, $n) {
  my ($from, $to) = ($n->start_char, $n->end_char);
  return map { _count_between($self->{heredocs}{$_}, $from, $to) } qw(
    tokens bodies
  );
}

# How many of the sorted @$at lie in [$from, $to)
sub _count_between($at, $from, $to) {
  return _first_at($at, $to) - _first_at($at, $from);
}

sub _first_at($at, $pos) {
  my ($lo, $hi) = (0, scalar @$at);
  while ($lo < $hi) {
    my $mid = ($lo + $hi) >> 1;
    $at->[$mid] < $pos ? ($lo = $mid + 1) : ($hi = $mid);
  }
  return $lo;
}

# Statement lists of a file or block: one statement per line, at most one
# blank line kept between them, comments attached to the line they were on.
# kids: only these of its children.
sub statements($self, $n, %opt) {
  my @kids = $opt{kids} ? @{$opt{kids}} : kids($n);
  if (!$opt{kids} && $n->type ne 'source_file') {
    shift @kids if @kids && is_tok($kids[0], '{');
    pop @kids if @kids && $kids[-1]->type eq '}';
  }
  shift @kids if $opt{skip_first_comment};
  my @items; # { doc, first, last, kind }
  my $ignore_next = !!0;
  my $i = 0;
  while ($i < @kids) {
    my $k = $kids[$i++];
    my $type = $k->type;

    if (is_tok($k, ';')) {
      if (@items && $items[-1]{kind} eq 'stmt') {
        push @{$items[-1]{doc}}, ';';
        $items[-1]{semi} = 1;
        $items[-1]{last} = $k;
        next;
      }
      push @items, {
        doc => [';'],
        first => $k,
        last => $k,
        kind => 'stmt',
        semi => 1,
      };
      next;
    }
    if ($type eq 'comment') {
      my $prev = $items[-1];
      if (
        $prev &&
        $k->start_row == last_row($prev->{last}) &&
        $prev->{kind} ne 'pod'
      ) {
        push @{$prev->{doc}}, line_suffix(' ' . $k->text);
        $prev->{last} = $k;
      } else {
        push @items, {
          doc => [$k->text],
          first => $k,
          last => $k,
          kind => 'comment',
        };
      }
      $ignore_next = 1 if is_ignore($k);
      next;
    }
    if ($type eq 'pod') {
      push @items, {
        doc => [$self->verbatim($k, $k, 'pod')],
        first => $k,
        last => $k,
        kind => 'pod',
      };
      next;
    }
    if ($type eq 'eof_marker') {
      # __END__ / __DATA__: the lines after it are data, byte for byte;
      # its own line ends as the code's do
      my ($line, $data) =
        substr($self->{src}, $k->end_char) =~ /\A([^\n]*?)\r?(?:\n(.*))?\z/s;
      $self->{data_section} = $data // '';
      push @{$self->{verbatim}}, [
        '__END__',
        $k->start_row + 1,
        $k->tree->root_node->end_row + 1,
      ];
      push @items, {
        doc => [$k->text . $line],
        first => $k,
        last => $k,
        kind => 'pod',
      };
      last;
    }
    if ($type eq 'ERROR' || $k->is_missing) {
      # The fragment the grammar gave up on mostly continues the statement
      # before it: both stay as written, the rest of the block is formatted.
      my $first = $k;
      if (@items && $items[-1]{kind} eq 'stmt') {
        $first = (pop @items)->{first};
        # what was recorded inside it is superseded
        @{$self->{verbatim}} =
          grep { $_->[1] <= $first->start_row } @{$self->{verbatim}};
      }
      push @items, {
        doc => [$self->verbatim($first, $k, 'parse error')],
        first => $first,
        last => $k,
        kind => 'stmt',
        semi => !!1,
      };
      next;
    }

    # A heredoc's body follows the line of its statement: the statement
    # and the bodies after it stay exactly as written.
    my ($tokens, $bodies) = $self->_heredoc_balance($k);
    if ($tokens > $bodies) {
      my $last = $k;
      my $pending = $tokens - $bodies;
      while ($pending && $i < @kids) {
        $last = $kids[$i++];
        $pending-- if $last->type eq 'heredoc_content';
      }
      # Its `;` below the terminator, which the grammar puts after the body
      $last = $kids[$i++] if $i < @kids && is_tok($kids[$i], ';');
      push @items, {
        doc => [$self->verbatim($k, $last, 'heredoc')],
        first => $k,
        last => $last,
        kind => 'stmt',
        semi => !!1,
      };
      $ignore_next = !!0;
      next;
    }
    # A statement that goes on after a body, as `print <<E` with its `;`
    # below the terminator: moved, the rest would join the terminator line.
    # Bodies in statements of a block inside are those statements' own.
    if ($bodies && _holds_own_body($k)) {
      push @items, {
        doc => [$self->verbatim($k, $k, 'heredoc')],
        first => $k,
        last => $k,
        kind => 'stmt',
        semi => !!1,
      };
      $ignore_next = !!0;
      next;
    }

    my ($doc, $kept);
    if ($ignore_next) {
      $doc = $self->verbatim($k, $k, 'perlier-ignore');
      $ignore_next = !!0;
    } elsif ($self->{keep}{key($k)}) {
      $doc = $self->verbatim($k, $k, 'left as written');
      $kept = 1;
    } else {
      $doc = eval { $self->fmt($k) };
      if (!defined $doc) {
        my $err = $@;
        die $err if ref $err ne 'HASH';
        $doc = $self->verbatim($k, $k, $err->{unformattable});
      }
    }
    push @items, {
      doc => [$doc],
      first => $k,
      last => $k,
      kind => 'stmt',
      # as written: also without a semicolon
      semi => $kept || $type ne 'expression_statement',
    };
  }

  my @out;
  my $prev;
  for my $it (@items) {
    if ($prev) {
      push @out, $it->{kind} eq 'pod' ? literalline() : hardline();
      if ($it->{first}->start_row > last_row($prev->{last}) + 1) {
        push @out, $it->{kind} eq 'pod' ? literalline() : hardline();
      }
    } elsif ($it->{kind} eq 'pod') {
      push @out, literalline();
    }
    # Every expression statement ends with a semicolon.
    if ($it->{kind} eq 'stmt' && !$it->{semi}) {
      my ($head, @rest) = @{$it->{doc}};
      $it->{doc} = [$head, ';', @rest];
    }
    push @out, $it->{doc};
    $prev = $it;
  }
  return \@out;
}

# Blocks of statements. 'always': broken even with one statement (sub
# bodies, if/for/while, ...). 'flat_ok': one statement may stay on one line
# (anonymous subs, map/grep/sort, do/eval); its semicolon then follows the
# layout. 'flat_keep' is 'flat_ok' with the semicolon kept as written: in
# map/grep a block guessed as an expression would change meaning.
sub block($self, $n, $mode, %opt) {
  my @kids = kids($n);
  if (grep { $_->is_missing } @kids) {
    die { unformattable => 'parse error' };
  }
  my @inner =
    grep { !is_tok($_, '{') && !($_->type eq '}' && !$_->is_named) } @kids;
  return '{}' if !@inner;

  # map {; "$_" => 1 }: the leading semicolon tells perl this is no hash
  my $open = @inner > 1 && is_tok($inner[0], ';') ? '{;' : '{';
  shift @inner if $open eq '{;';
  my @stmts = grep { $_->is_named } @inner;
  my $hash =
    @stmts == 1 &&
    $stmts[0]->type eq 'block_statement' &&
    _maybe_hash($stmts[0]);
  my $one =
    @stmts == 1 &&
    ($stmts[0]->type eq 'expression_statement' || $hash) &&
    !grep { $_->type eq 'comment' } @inner;
  # Hugged (expanded), the block is broken, but its one statement keeps the
  # semicolon rules of the flat form
  if ($mode ne 'always' && $one) {
    my $semi = grep { is_tok($_, ';') } @inner;
    # sub { { a => 1 } }: a semicolon after the hash would read as a block's
    $mode = 'flat_keep'
      if $hash || (kids($stmts[0]))[0]->type eq 'anonymous_hash_expression';
    my $stmt = $self->fmt($stmts[0]);
    my $end = $mode eq 'flat_keep' ? ($semi ? ';' : '') : if_break(';', '');
    return group(
      [$open, indent([line(), $stmt, $end]), line(), '}'],
      break => !!$opt{expanded},
    );
  }
  die { unformattable => 'block starting with ;' } if $open eq '{;';
  # A comment on the line of `{` stays there: `## no critic` applies to the
  # line it is on
  my ($brace) = grep { is_tok($_, '{') } @kids;
  my $first = $inner[0];
  my $brace_comment =
    $brace &&
    $first->type eq 'comment' &&
    $first->start_row == $brace->start_row;
  my @head = ('{');
  push @head, line_suffix(' ' . $first->text) if $brace_comment;
  return group([@head, hardline(), '}'], break => !!1)
    if $brace_comment && @inner == 1;
  my $body = $self->statements($n, skip_first_comment => $brace_comment);
  return group(
    [@head, indent([hardline(), $body]), hardline(), '}'],
    break => !!1,
  );
}

$PRINTER{block} = sub ($self, $n) { $self->block($n, 'always') };

# In a dereference, `{ EXPR }` may be what perl takes for an anonymous hash
# (`%{ { __PACKAGE__->fields } }`): a semicolon would break it.
$PRINTER{block_statement} = sub ($self, $n) {
  return $self->block(
    $n,
    _in_deref_block($n) || _maybe_hash($n) ? 'flat_keep' : 'always',
  );
};

my %HASH_LIKE = map { $_ => 1 } qw(list_expression hash hash_deref_expression);

# `{ $_->%{qw(a b)}, c => 1 }` in map: the grammar reads a block, perl may
# read a hash. Without any semicolon both read the same, so none is added.
sub _maybe_hash($n) {
  my @inner = grep { $_->is_named } kids($n);
  return !!0
    if grep({ is_tok($_, ';') } kids($n)) ||
      @inner != 1 ||
      $inner[0]->type ne 'expression_statement';
  # In value position (map's block, a sub's last statement) anything can be
  # a hash: { $_->%{qw(a b)} }
  my $parent = $n->parent;
  my @siblings = $parent ? grep { $_->is_named } kids($parent) : ();
  return !!1
    if $parent->type eq 'block' &&
      @siblings &&
      $siblings[-1]->start_char == $n->start_char;
  my ($expr) = grep { $_->is_named } kids($inner[0]);
  return !!($expr && $HASH_LIKE{$expr->type});
}

sub _in_deref_block($n) {
  my $block = $n->parent;
  return !!0 if !$block || $block->type ne 'block' || !$block->parent;
  return $block->parent->type =~ /^(?:varname|\w+_deref_expression)$/;
}

$PRINTER{expression_statement} = sub ($self, $n) {
  return [map { $self->fmt($_) } kids($n)];
};

# This module's rules, by node type, for Perlier::Formatter's dispatch
sub printers() {
  return %PRINTER;
}

# The types among them whose printers place comments among their children
# themselves
sub comment_aware() {
  return qw(block block_statement);
}

1;
