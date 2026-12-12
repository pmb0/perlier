package Perlier::Formatter;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

# Turns a tree-sitter-perl syntax tree into a Perlier::Doc. Every rule
# here only decides *where* a layout may break; whether it does is up to
# Perlier::Printer.
#
# Same code, same output: nodes without a rule of their own are printed
# token by token, spaced by the kinds of the tokens, never by the source
# (generic printing). Only what cannot be formatted safely (parse errors,
# heredocs, some comments) keeps the original text of its statement.

use Perlier::Doc qw(:all);

# Printers that place comments among their children themselves. Any other
# node with a comment as a direct child is printed generically, which
# keeps the comment where it was relative to its neighbours.
my %COMMENT_AWARE = map { $_ => 1 } qw(
  source_file block block_statement function_call_expression
  func1op_call_expression postfix_conditional_expression postfix_loop_expression
  postfix_for_expression method_call_expression quoted_word_list
  anonymous_array_expression anonymous_hash_expression parenthesized_expression
  signature binary_expression lowprec_logical_expression equality_expression
  relational_expression return_expression
);

# Leaves of the syntax that are printed exactly as written: their insides
# are whitespace-significant or not understood by the grammar at all.
my %VERBATIM = map { $_ => 1 } qw(
  comment pod string_literal interpolated_string_literal match_regexp
  substitution_regexp quoted_regexp transliteration_expression command_string
  heredoc_token command_heredoc_token heredoc_content data_section number
  version prototype attrlist fileglob_expression unterminated_quote ERROR
);

# Items too plain to break
my %SHORT = map { $_ => 1 } qw(
  scalar bareword number string_literal interpolated_string_literal
  func0op_call_expression quoted_regexp
);

my %HUGGABLE = map { $_ => 1 } qw(
  anonymous_subroutine_expression anonymous_hash_expression
  anonymous_array_expression quoted_word_list
);

# Operators that chain into one flat group, by precedence level: a && b
# && c breaks as one, a && b || c keeps the && part as a nested group.
my %PRECEDENCE = (
  (map { $_ => 1 } qw(or xor)),
  and => 2,
  (map { $_ => 3 } ('||', '//')),
  '&&' => 4,
  (map { $_ => 5 } qw(| ^)),
  '&' => 6,
  (map { $_ => 7 } qw(== != <=> eq ne cmp ~~)),
  (map { $_ => 8 } qw(< > <= >= lt gt le ge)),
  (map { $_ => 9 } qw(<< >>)),
  (map { $_ => 10 } qw(+ - .)),
  (map { $_ => 11 } qw(* / % x)),
  (map { $_ => 12 } qw(=~ !~)),
  '**' => 13,
  (map { $_ => 2.5 } qw(.. ...)),
);

my %STATEMENTS = map { $_ => 1 } qw(source_file block);

# trailing_comma, bracket_spacing: Prettier's options of those names.
# keep: the statements to leave as written, by Perlier::Formatter::key.
sub new($class, %opt) {
  return bless {
    src => $opt{src},
    trailing_comma => $opt{trailing_comma} // !!1,
    bracket_spacing => $opt{bracket_spacing} // !!1,
    keep => $opt{keep} // {},
    verbatim => [],
  }, $class;
}

# The lines after __END__ or __DATA__, as written: perl reads them as data
sub data_section($self) {
  return $self->{data_section};
}

# Regions left as written, for the report: [reason, first row, last row].
sub verbatim_regions($self) {
  my %seen;
  return grep { !$seen{join ',', @$_}++ } @{$self->{verbatim}};
}

sub format_tree($self, $root) {
  $self->{heredocs} //= _heredoc_positions($root);
  my $doc = eval { [$self->statements($root), hardline()] };
  return $doc if $doc;
  my $err = $@;
  die $err if ref $err ne 'HASH';
  # Not even the statements of the file could be told apart.
  $self->{verbatim} = [[$err->{unformattable}, 1, $root->end_row + 1]];
  delete $self->{data_section};
  return $self->{src};
}

# Some of the statements of $list (the file or a block), from its children
# @$kids on, as statements() prints them; undef if they cannot be told
# apart. $root is the tree's.
sub format_statements($self, $root, $list, $kids) {
  $self->{heredocs} //= _heredoc_positions($root);
  my $doc = eval { $self->statements($list, kids => $kids) };
  return $doc if $doc;
  die $@ if ref $@ ne 'HASH';
  return undef;
}

# --- dispatch -------------------------------------------------------------

my %PRINTER;

# Alternative layouts format the same node again (a hugged last item, a
# list below its head): each node's doc is made once. Docs are values, so
# sharing them is safe; a refusal (die) is not cached and recurs.
sub fmt($self, $n) {
  return $n->text if !$n->is_named;
  my $key = $n->start_char . ':' . $n->end_char . ':' . $n->type;
  return $self->{memo}{$key} //= $self->_fmt($n);
}

sub _fmt($self, $n) {
  my $type = $n->type;
  if ($type eq 'pod' || $type eq 'heredoc_content' || $type eq 'data_section') {
    die { unformattable => "$type inside an expression" };
  }
  return $self->leaf_text($n) if $VERBATIM{$type} || !$n->child_count;
  # Some nodes own text outside their children (-bareword): keep whole.
  return $self->leaf_text($n) if !$n->children_cover;
  my $printer = $PRINTER{$type};
  if (
    $printer &&
    !$COMMENT_AWARE{$type} &&
    grep { $_->type eq 'comment' } $n->child_nodes
  ) {
    $printer = undef;
  }
  return $printer ? $printer->($self, $n) : $self->generic($n);
}

sub leaf_text($self, $n) {
  if ($n->type eq 'ERROR' || $n->is_missing) {
    die { unformattable => 'parse error' };
  }
  return _single_quoted($n) // $n->text;
}

# As Perl::Critic's ProhibitInterpolationOfLiterals: "..." that interpolates
# and escapes nothing is '...', so that a double quote says it does
sub _single_quoted($n) {
  return undef if $n->type ne 'interpolated_string_literal';
  return $n->text =~ /\A"([^\$\@\\'"]*)"\z/ ? "'$1'" : undef;
}

# qr{\n...}x, "a\n b": a literal over several lines, printed as written
sub _multiline_literal($n) {
  return !!0 if index($n->text, "\n") < 0;
  return (
    $VERBATIM{$n->type} || ($n->type eq 'quoted_word_list' && !_qw_parts($n))
  );
}

sub _holds_multiline_literal($item) {
  my @todo = grep { index($_->text, "\n") >= 0 } @{$item->{parts}};
  while (my $n = shift @todo) {
    return !!1 if _multiline_literal($n);
    push @todo, grep { index($_->text, "\n") >= 0 } kids($n)
      if !$VERBATIM{$n->type};
  }
  return !!0;
}

# $s =~ s{\n...}{...}: the right side of a binding that is such a literal
sub _starts_multiline_literal($n) {
  return !!1 if _multiline_literal($n);
  my @kids = grep { $_->type ne 'comment' } kids($n);
  return (
    $n->type eq 'binary_expression' &&
    @kids == 3 &&
    _multiline_literal($kids[2])
  );
}

# What names a node across formatters of the same source
sub key($n) {
  return $n->start_char . ':' . $n->end_char;
}

# Children in source order, with the original text in between.
sub kids($n) {
  return $n->child_nodes;
}

sub is_tok($n, $text) {
  return !$n->is_named && $n->text eq $text;
}

sub last_row($n) {
  # A node ending with its newline ends on the row before.
  my $row = $n->end_row;
  return $row > $n->start_row && $n->end_column == 0 ? $row - 1 : $row;
}

# --- generic printing ------------------------------------------------------

# How generic printing spaces the tokens of the nodes without a printer of
# their own. Tight: variables, subscripts, dereferences, unary and increment
# operators. Spaced: keywords and their operands. t/node-types.t checks that
# every node type of the grammar has a rule.
my %TIGHT = map { $_ => 1 } qw(
  scalar array hash container_variable slice_container_variable
  keyval_container_variable varname arraylen arraylen_deref_expression glob
  glob_slot_expression glob_deref_expression hash_element_expression
  array_element_expression slice_expression anonymous_slice_expression
  keyval_expression array_deref_expression hash_deref_expression
  code_deref_expression scalar_deref_expression amper_deref_expression
  refalias_variable coderef_call_expression refgen_expression unary_expression
  postinc_expression preinc_expression postdec_expression predec_expression
  function method filehandle readline_expression stub_expression
  func0op_call_expression label autoquoted_bareword bareword package identifier
  boolean filename mandatory_parameter slurpy_parameter named_parameter
  attribute attribute_name yadayada
);
my %SPACED = map { $_ => 1 } qw(
  list_expression func1op_call_expression logical_not_expression
  localization_expression undef_expression require_expression
  require_version_expression goto_expression loopex_expression indirect_object
  optional_parameter variable_group use_version_statement package_statement
  phaser_statement class_phaser_statement class_statement role_statement
  for_statement cstyle_for_statement try_statement defer_statement
  async_block_expression await_expression statement_label
);

# The rule generic printing follows for a node type: tight, spaced, or
# undef for a type it knows nothing about (then: spaced).
sub generic_rule($type) {
  return $TIGHT{$type} ? 'tight' : $SPACED{$type} ? 'spaced' : undef;
}

# Types printed by rules of their own, or as written
sub has_printer($type) {
  return !!($PRINTER{$type} || $VERBATIM{$type});
}

# Words after which `(` is not a call's: `my (...)`, `if (...)`.
my %SPACED_BEFORE_PAREN = map { $_ => 1 } qw(
  my our local state return if unless while until for foreach elsif catch and or
  not xor x lt gt le ge eq ne cmp
);

# Character pairs that would fuse into another operator when written
# together: `- -1` must not become `--1`, `! ~$x` not `!~$x`.
my %FUSES = map { $_ => 1 } qw(
  -- ++ -> -= += *= /= .= %= &= |= ^= ** << >> <= >= == != =~ !~ ~~ && || // ..
  :: =>
);

# Token by token, spaced by the kinds of the neighbouring tokens only, never
# by how the source happened to be spaced: same code, same output.
sub generic($self, $n) {
  my @kids = kids($n);
  return $self->leaf_text($n) if !@kids;
  # A list's trailing comma means nothing; an enclosing list may add its own
  pop @kids
    if $n->type eq 'list_expression' && @kids > 1 && is_tok($kids[-1], ',');
  my $tight = $TIGHT{$n->type};
  my @out;
  my $prev;
  my $prev_doc;
  for my $k (@kids) {
    my $doc = $self->_generic_child($n, $k, $tight);
    if ($prev) {
      push @out, $self->_separator($n, $prev, $k, $tight, $prev_doc, $doc);
    }
    push @out, $doc;
    ($prev, $prev_doc) = ($k, $doc);
  }
  return \@out;
}

sub _generic_child($self, $n, $k, $tight) {
  return $self->fmt($k) if $k->type ne 'block';
  return $self->block($k, 'always') if $n->type =~ /_statement\z/;
  # ${ \ ... }, @{ $x }, print {$fh} ...: a deref block is no code block
  if (
    $tight ||
    $n->type eq 'indirect_object' &&
      (kids($n->parent))[0]->text =~ /^(?:print|printf|say|exec|system)\z/
  ) {
    my @stmts = grep { $_->is_named } kids($k);
    if (
      @stmts == 1 &&
      $stmts[0]->type =~ /^(?:expression|block)_statement$/ &&
      !grep { is_tok($_, ';') } kids($k)
    ) {
      my $inner = $self->fmt($stmts[0]);
      my ($expr) = grep { $_->is_named } kids($stmts[0]);
      return ['{', $inner, '}'] if !$tight || !$expr || _simple_argument($expr);
      # @{ $x || [] } breaks as Prettier's (a || b): inside its delimiters
      # before inside what they hold
      return group(['{', indent([softline(), $inner]), softline(), '}']);
    }
  }
  return $self->block($k, 'flat_keep');
}

sub _separator($self, $n, $prev, $k, $tight, $prev_doc, $doc) {
  return hardline() if $prev->type eq 'comment';
  if ($k->type eq 'comment') {
    return $k->start_row == last_row($prev) ? ' ' : hardline();
  }
  my $t = $k->is_named ? '' : $k->text;
  my $p = $prev->is_named ? '' : $prev->text;
  return ' ' if $p eq ',' && $t ne ')' && $t ne ']';
  return '' if $t eq ',' || $t eq ';' || $t eq ')' || $t eq ']';
  return '' if $p eq '(' || $p eq '[';
  return '' if $t eq '->' || $p eq '->';
  return '' if $t eq ':' && $n->type eq 'statement_label';
  return '' if $p eq ':' && $k->type eq 'attrlist';
  if ($tight) {
    my ($last) = _edge_text($prev_doc, -1);
    my ($first) = _edge_text($doc, 0);
    # Not sure what meets: a space never fuses tokens
    return ' ' if !defined $last || !defined $first;
    return ' ' if $last =~ /\w/ && $first =~ /\w/ || $FUSES{"$last$first"};
    # - f($x) is minus a call, -f($x) a filetest. -abc => is a string
    # either way, as long as it is no single letter, which a filetest is.
    return ''
      if $last eq '-' &&
        $k->type eq 'autoquoted_bareword' &&
        length $k->text > 1;
    return $last eq '-' && $first =~ /[A-Za-z_]/ ? ' ' : '';
  }
  return ' ' if $k->type eq 'block';
  if ($t eq '(') {
    my $call = $prev->is_named
      ? $prev->type =~ /^(?:function|bareword|method)$/
      : $p =~ /^\w+$/ && !$SPACED_BEFORE_PAREN{$p};
    return $call ? '' : ' ';
  }
  return ' ';
}

# First or last character a doc prints (undef if it cannot tell).
sub _edge_text($doc, $end) {
  while (ref $doc) {
    if (ref $doc eq 'ARRAY') {
      my @parts = grep {
        !ref $_ ? length $_ : ref $_ ne 'HASH' || $_->{t} ne 'break_parent'
      } @$doc;
      return if !@parts;
      $doc = $parts[$end];
      next;
    }
    if ($doc->{t} eq 'cgroup') {
      # Every alternative prints the same tokens at its edges
      $doc = $doc->{states}[0];
      next;
    }
    return if $doc->{t} ne 'group' && $doc->{t} ne 'indent';
    $doc = $doc->{c};
  }
  return if !defined $doc || !length $doc;
  return substr $doc, $end, 1;
}

# Original text of a node (or of a range of nodes). Re-indented when no
# multi-line literal lies within, else kept byte for byte.
sub verbatim($self, $first, $last = $first, $reason = 'verbatim') {
  my $text = _written(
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

# The text of the nodes from $first to $last. A statement the grammar
# closes with a made-up token, as `)`, ends where that token was put: after
# the whitespace that follows the code. POD keeps all its text.
sub _written($src, $first, $last, %opt) {
  my $text = substr $src,
    $first->start_char,
    $last->end_char - $first->start_char;
  my $end = $opt{keep_space} ? qr/\n\z/ : qr/\s+\z/;
  return $text =~ s/$end//r;
}

# A `# perlier-ignore` comment: the next statement stays as written, also
# with other comments between them
sub is_ignore($node) {
  return $node->type eq 'comment' && $node->text =~ /^#\s*perlier-ignore\b/;
}

# The first and last line of that text, counted from 1
sub lines($src, $first, $last = $first) {
  my $rows = _written($src, $first, $last) =~ tr/\n//;
  return ($first->start_row + 1, $first->start_row + 1 + $rows);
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

# --- statements ------------------------------------------------------------

# Where heredoc tokens and bodies start, in order: counted per statement by
# range, not by walking each statement's subtree again
sub _heredoc_positions($root) {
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

# format NAME =, then its picture lines as written, from column 0
$PRINTER{format_statement} = sub ($self, $n) {
  my @kids = kids($n);
  my $content = pop @kids;
  my @lines = split /\n/, $content->text;
  shift @lines; # the rest of the line after `=`
  return [
    join(' ', map { $_->text } @kids),
    literalline(),
    join_docs(literalline(keep_space => 1), @lines),
  ];
};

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
  if ($mode ne 'always' && $one && !$opt{break}) {
    my $semi = grep { is_tok($_, ';') } @inner;
    # sub { { a => 1 } }: a semicolon after the hash would read as a block's
    $mode = 'flat_keep'
      if $hash || (kids($stmts[0]))[0]->type eq 'anonymous_hash_expression';
    my $stmt = $self->fmt($stmts[0]);
    my $end = $mode eq 'flat_keep' ? ($semi ? ';' : '') : if_break(';', '');
    return group([$open, indent([line(), $stmt, $end]), line(), '}']);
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

# --- lists -------------------------------------------------------------------

# Splits list children into items at commas; `=>` keeps key and value in
# one item. Comments go before the next item (own line) or after the
# previous one (same line).
sub list_items($self, @nodes) {
  @nodes = map { $_->type eq 'list_expression' ? kids($_) : $_ } @nodes;
  my @items;
  my $cur;
  my $last_tok;
  my @leading;
  my $trailing_comma = !!0;
  my $prev;
  my $blank = !!0;
  for my $k (@nodes) {
    # A blank line before an item (or its comments) is kept, as in Prettier.
    $blank = 1
      if $prev && !$cur && !@leading && $k->start_row > last_row($prev) + 1;
    $prev = $k;
    if (is_tok($k, ',')) {
      if ($cur) {
        push @items, $cur;
        $cur = undef;
      }
      $trailing_comma = 1;
      $last_tok = $k;
      next;
    }
    if (is_tok($k, '=>')) {
      die { unformattable => 'list with empty element' } if !$cur;
      push @{$cur->{parts}}, undef;
      $last_tok = $k;
      next;
    }
    if ($k->type eq 'comment') {
      my $same_line = $last_tok && $k->start_row == last_row($last_tok);
      if ($same_line && !$cur && @items) {
        push @{$items[-1]{trailing}}, $k->text;
      } elsif ($same_line && $cur && defined $cur->{parts}[-1]) {
        push @{$cur->{trailing}}, $k->text;
      } elsif ($cur) {
        die { unformattable => 'comment inside a list element' };
      } else {
        push @leading, $k->text;
      }
      next;
    }
    $trailing_comma = !!0;
    if ($cur && defined $cur->{parts}[-1]) {
      die { unformattable => 'list elements without separator' };
    }
    if (!$cur) {
      $cur = {
        parts => [undef],
        leading => [splice @leading],
        trailing => [],
        blank => $blank,
      };
      $blank = !!0;
    }
    $cur->{parts}[-1] = $k;
    $last_tok = $k;
  }
  push @items, $cur if $cur;
  if (@items && grep { !defined } @{$items[-1]{parts}}) {
    die { unformattable => 'list ends with =>' };
  }
  return {
    items => \@items,
    dangling => \@leading,
    trailing_comma => $trailing_comma,
  };
}

# As Prettier's object properties: an operator chain as a value moves below
# its key before it breaks itself
my %CHAIN = map { $_ => 1 } qw(
  binary_expression equality_expression relational_expression
);

# As Prettier's quoteProps "as-needed": => quotes a name on its left, so
# quotes around one go. Only in hashes, as Prettier only in objects: the
# first argument of a call, `it 'works' => sub {...}`, is a string. Not
# around numbers: '1' is a string, 1 is not, which a list shows, as in
# JSON. __END__ and __DATA__ would end the code to the grammar.
sub _bare_key($n) {
  return undef if $n->type !~ /\A(?:interpolated_)?string_literal\z/;
  my $list = $n->parent;
  my $holder = $list && $list->type eq 'list_expression' && $list->parent;
  return undef
    if !$holder ||
      $holder->type !~ /\A(?:anonymous_hash|parenthesized)_expression\z/;
  my ($open, $content, $close) = $n->child_nodes;
  return undef
    if !$close ||
      $n->child_count != 3 ||
      $open->text !~ /\A['"]\z/ ||
      $content->type ne 'string_content';
  my $name = $content->text;
  return undef
    if $name !~ /\A[A-Za-z_]\w*\z/ || $name =~ /\A__(?:END|DATA)__\z/;
  return $name;
}

sub item_doc($self, $item, $expand_last = !!0) {
  my @parts = @{$item->{parts}};
  my $key = sub ($n) { _bare_key($n) // $self->fmt($n) };
  if (!$expand_last && @parts == 2 && $CHAIN{$parts[1]->type}) {
    return [
      $key->($parts[0]),
      ' =>',
      group(indent([line(), $self->fmt($parts[1])])),
    ];
  }
  # Hugged, only the last part may break: `KEY => sub {` stays on one line.
  my @docs = map {
    $expand_last ? flat_doc($key->($_)) : $key->($_)
  } @parts[0 .. $#parts - 1];
  push @docs,
    $expand_last ? $self->expanded($parts[-1]) : $self->fmt($parts[-1]);
  return join_docs(' => ', @docs);
}

# A huggable node printed in its broken form, for "last argument
# expansion": foo($x, sub {\n ...\n}) instead of breaking every argument.
sub expanded($self, $n) {
  return $self->fmt($n) if _multiline_literal($n);
  my $t = $n->type;
  return $self->anon_sub($n, break => 1)
    if $t eq 'anonymous_subroutine_expression';
  return $self->word_list($n, break => 1) if $t eq 'quoted_word_list';
  return $self->delimited($n, break => 1);
}

sub _huggable_item($item) {
  my $last = $item->{parts}[-1];
  return !!1 if _multiline_literal($last);
  my $t = $last->type;
  return !!0 if !$HUGGABLE{$t};
  return !!1 if $t eq 'anonymous_subroutine_expression';
  # [], {} and qw() have nothing to expand
  if ($t eq 'quoted_word_list') {
    my $qw = _qw_parts($last);
    return !!($qw && @{$qw->{words}});
  }
  return $last->child_count > 2;
}

# As Prettier: the last item expands, unless the one before it is of the
# same kind, ([1, 2], [3, 4]), which would then look unlike it
sub _hugs_last(@items) {
  return !!0 if !_huggable_item($items[-1]);
  return !!1 if @items < 2 || @{$items[-2]{parts}} != 1;
  return $items[-2]{parts}[0]->type ne $items[-1]{parts}[-1]->type;
}

# As Prettier's printArguments: hugging the last item is no option when
# something before what it expands must break, also a key of that item
sub _breaks_before_hug($self, $items, $docs) {
  my @parts = @{$items->[-1]{parts}};
  return (
    grep({ will_break($_) } @$docs[0 .. $#$docs - 1]) ||
    grep({ will_break($self->fmt($_)) } @parts[0 .. $#parts - 1])
  );
}

# open + items + close, Prettier style: flat if it fits, else one item
# per line with a trailing comma.
sub list_doc($self, $open, $close, $nodes, %opt) {
  my $l = $self->list_items(@$nodes);
  my @items = @{$l->{items}};
  my @dangling = @{$l->{dangling}};
  return "$open$close" if !@items && !@dangling;

  my $comments =
    @dangling || grep { @{$_->{leading}} || @{$_->{trailing}} } @items;
  # After `map {...} @x` too: reparsed, the comma ends map's list, which
  # means the same and prints the same (a bare list drops its own).
  my $trailing =
    $opt{trailing_comma} && $self->{trailing_comma} ? if_break(',') : '';
  my $pad = $opt{spaced} ? line() : softline();

  my @docs = map { $self->item_doc($_) } @items;
  my @body;
  for my $i (0 .. $#items) {
    push @body, softline() if $i && $items[$i]{blank};
    push @body, map { [$_, hardline()] } @{$items[$i]{leading}};
    push @body, $docs[$i];
    push @body, $i < $#items ? ',' : $trailing;
    push @body,
      map { (line_suffix(" $_"), break_parent()) } @{$items[$i]{trailing}};
    push @body, line() if $i < $#items;
  }
  push @body, map { [hardline(), $_] } @dangling;
  # A literal over several lines before the last item would leave the
  # items after it hanging on its last line, as Prettier's literal lines
  # break the list around them
  my $multiline =
    grep { _holds_multiline_literal($_) } @items[0 .. $#items - 1];
  my $broken = group(
    [$open, indent([$pad, @body]), $pad, $close],
    break => !!$opt{break} || $multiline,
  );

  return $broken
    if $comments ||
      !$opt{hug} ||
      $opt{break} ||
      $multiline ||
      !_hugs_last(@items);
  return $broken if $self->_breaks_before_hug(\@items, \@docs);

  my $sp = $opt{spaced} ? ' ' : '';
  my @init = map { ($_, ', ') } @docs[0 .. $#docs - 1];
  my $hugged = $self->item_doc($items[-1], !!1);
  return conditional_group(
    [$open, $sp, @init, $docs[-1], $sp, $close],
    [$open, $sp, @init, group($hugged, break => !!1), $sp, $close],
    group([$open, indent([$pad, @body]), $pad, $close], break => !!1),
  );
}

# A list without delimiters after its head (`die`, `use Module`, `map
# {...}`): head and items on one line if they fit, else one item per line,
# the first beside the head (a head alone on its line reads like a
# statement of its own), without a trailing comma: there is no closing
# delimiter. A single item breaks itself.
sub bare_list_doc($self, $head, $nodes, %opt) {
  my $l = $self->list_items(@$nodes);
  my @items = @{$l->{items}};
  die { unformattable => 'comment after a list without parentheses' }
    if @{$l->{dangling}};
  return $head if !@items;
  my @docs = map { $self->item_doc($_) } @items;
  return $self->_commented_bare_list($head, \@items, \@docs)
    if grep { @{$_->{leading}} || @{$_->{trailing}} } @items;
  # As Prettier's printArguments: an item before the last that must break
  # puts all items below the head
  my $forced = grep { will_break($_) } @docs;
  my $broken = sub (%opt) {
    my ($first, @rest) = @docs;
    return [$head, ' ', $first] if !@rest;
    my $beside = group(
      [
        $head,
        ' ',
        $first,
        ',',
        indent([line(), join_docs([',', line()], @rest)]),
      ],
      %opt,
    );
    return $beside
      if $SHORT{$items[0]{parts}[0]->type} || @{$items[0]{parts}} > 1;
    my $below = group(
      [$head, indent([line(), join_docs([',', line()], @docs)])],
      break => !!1,
    );
    # A first item that would break leaves the rest hanging below its
    # closing line: then all items go below the head
    return $below if will_break($first);
    my $first_beside = [
      $head,
      ' ',
      flat_doc($first),
      group(
        [',', indent([line(), join_docs([',', line()], @rest)])],
        break => !!1,
      ),
    ];
    # A later item that must break: as when it breaks for its length, which
    # rules out all on one line
    return conditional_group($first_beside, $below) if $forced;
    return conditional_group(
      [$head, ' ', join_docs(', ', @docs)],
      $first_beside,
      $below,
    );
  };
  # map {...} LIST with a block that breaks: the flat alternatives below
  # would measure only up to its first line break, so the list goes on its
  # closing line and breaks there on its own
  return _after_closing_line($head, @docs) if will_break($head);
  if (_leads_with_block(@items)) {
    # dies {...}, qr//: the block stays with its call; the rest goes below
    # it, unless the block itself does not fit
    my ($first, @rest) = @docs;
    # is_deeply { X->env }, {...}: the last argument expands as usual
    my @init = @rest[0 .. $#rest - 1];
    my @hug_last =
      _huggable_item($items[-1]) &&
        !$self->_breaks_before_hug([@items[1 .. $#items]], \@rest)
        ? [
          $head,
          ' ',
          flat_doc($first),
          (map { (', ', $_) } @init),
          ', ',
          group($self->item_doc($items[-1], !!1), break => !!1),
        ]
        : ();
    # One line measures only up to a forced break: it hides the rest
    my @one_line = grep({ will_break($_) } @rest)
      ? ()
      : [$head, ' ', join_docs(', ', @docs)];
    return conditional_group(
      @one_line,
      @hug_last,
      [
        $head,
        ' ',
        flat_doc($first),
        group(
          [
            ',',
            $opt{in_list}
              ? [line(), join_docs([',', line()], @rest)]
              : indent([line(), join_docs([',', line()], @rest)]),
          ],
          break => !!1,
        ),
      ],
      [
        $head,
        ' ',
        group($self->item_doc($items[0], !!1), break => !!1),
        map { (', ', $_) } @rest,
      ],
    );
  }
  if (_hugs_first(@items)) {
    my @tail = map { (', ', $_) } @docs[1 .. $#docs];
    return conditional_group(
      [$head, ' ', $docs[0], @tail],
      [$head, ' ', group($self->item_doc($items[0], !!1), break => !!1), @tail],
      $broken->(break => !!1),
    );
  }
  return $broken->() if !_hugs_last(@items);
  return $broken->() if $self->_breaks_before_hug(\@items, \@docs);
  my @init = map { ($_, ', ') } @docs[0 .. $#docs - 1];
  return conditional_group(
    [$head, ' ', @init, $docs[-1]],
    [$head, ' ', @init, group($self->item_doc($items[-1], !!1), break => !!1)],
    $broken->(break => !!1),
  );
}

# bless {...}, $class: the first item expands, the short rest follows its
# closing brace, like Prettier's setTimeout(function () {...}, 500)
# dies { X->new }, lives { my $x = f() }: one item in braces that makes no
# list is a block to perl (a `&` prototype the grammar cannot know);
# { %h } and { map ... } stay hashes
my %MAKES_LIST = map { $_ => 1 } qw(
  hash array list_expression quoted_word_list map_grep_expression
  sort_expression hash_deref_expression array_deref_expression
);

sub _block_like_braces($inner) {
  my @named = grep { $_->is_named && $_->type ne 'comment' } @$inner;
  return @named == 1 && !$MAKES_LIST{$named[0]->type};
}

# The grammar reads `like dies {...}, qr//` as dies({...}, qr//), but qr//
# is like's: dies {...} is one argument there, which Prettier would not hug
sub _leads_with_block(@items) {
  my $first = $items[0]{parts}[0];
  return (
    @items > 1 &&
    @{$items[0]{parts}} == 1 &&
    $first->type eq 'anonymous_hash_expression' &&
    _block_like_braces([inside($first, '{', '}')])
  );
}

sub _hugs_first(@items) {
  return (
    @items > 1 &&
    @{$items[0]{parts}} == 1 &&
    _huggable_item($items[0]) &&
    !grep { @{$_->{parts}} > 1 || !$SHORT{$_->{parts}[0]->type} } @items[1 ..
      $#items]
  );
}

# map {...} LIST, grep, sort, first {...} LIST, print {$fh} LIST: whether
# the node is such a stage, by its shape alone.
sub _is_stage($n) {
  my @kids = kids($n);
  return !!0 if @kids < 2;
  my $t = $n->type;
  return $kids[1]->type eq 'block'
    if $t eq 'map_grep_expression' || $t eq 'sort_expression';
  return $kids[1]->type eq 'indirect_object' && !_modulus($n)
    if $t eq 'ambiguous_function_call_expression';
  return !!0;
}

# map {...} grep {...} @x: a stage applied to another
sub _feeds_on_stage($n) {
  my (undef, undef, @rest) = kids($n);
  return @rest == 1 && _is_stage($rest[0]);
}

# A stage's head (keyword and block or object) and the list it applies to.
sub _stage($self, $n) {
  my ($kw, $object, @rest) = kids($n);
  # `stderr_of {...}`, `print {$fh}`: the grammar reads the braces after a
  # name as an indirect object, which holds statements in the first
  my $doc =
    $object->type eq 'block' ||
      grep({ $_->type =~ /_statement$/ } kids($object))
      ? $self->block($object, 'flat_keep')
      : $self->generic($object);
  return ([$self->generic_or_text($kw), ' ', $doc], \@rest);
}

# Stages applied to one another (sum0 map {...} grep {...} @x) read like a
# call chain and break like one: one stage per line.
sub stages($self, $n) {
  my ($head, $rest) = $self->_stage($n);
  my @heads = ($head);
  while (@$rest == 1 && _is_stage($rest->[0])) {
    (my $h, $rest) = $self->_stage($rest->[0]);
    push @heads, $h;
  }
  if (@heads == 1) {
    return $self->bare_list_doc($head, $rest) if will_break($head);
    # map {...} LIST that does not fit: the list below its block, one item
    # per line, like the list of a chain of stages
    my $l = $self->list_items(@$rest);
    return $self->bare_list_doc($head, $rest)
      if @{$l->{items}} < 2 ||
        @{$l->{dangling}} ||
        grep { @{$_->{leading}} || @{$_->{trailing}} } @{$l->{items}};
    my @docs = map { $self->item_doc($_) } @{$l->{items}};
    # When the block itself must break, as if it were written broken
    return conditional_group(
      [$head, ' ', join_docs(', ', @docs)],
      group(
        [flat_doc($head), indent([line(), join_docs([',', line()], @docs)])],
        break => !!1,
      ),
      _after_closing_line($head, @docs),
    );
  }
  # The list the chain starts from goes on a line of its own, too
  my $l = $self->list_items(@$rest);
  die { unformattable => 'comment in a list without parentheses' }
    if @{$l->{dangling}} ||
      grep { @{$_->{leading}} || @{$_->{trailing}} } @{$l->{items}};
  my @docs = map { $self->item_doc($_) } @{$l->{items}};
  push @heads, group(join_docs([',', line()], @docs)) if @docs;
  my ($first, @more) = @heads;
  return group([$first, indent([map { (line(), $_) } @more])]);
}

# Comments among the items: one item per line, the first beside the head
# unless a comment comes before it, as in a list in parentheses
sub _commented_bare_list($self, $head, $items, $docs) {
  my @body;
  for my $i (0 .. $#$items) {
    my $item = $items->[$i];
    push @body, hardline() if $i;
    push @body, softline() if $i && $item->{blank};
    push @body, map { [$_, hardline()] } @{$item->{leading}};
    push @body, $docs->[$i], $i < $#$items ? ',' : '';
    push @body,
      map { (line_suffix(" $_"), break_parent()) } @{$item->{trailing}};
  }
  my $beside = !@{$items->[0]{leading}};
  return [
    $head,
    $beside ? (' ', shift(@body), shift(@body)) : (),
    indent([$beside ? () : hardline(), @body]),
    break_parent(),
  ];
}

# HEAD {\n...\n} LIST: the list follows the block's closing line, and breaks
# there on its own
sub _after_closing_line($head, $first, @rest) {
  return [
    $head,
    ' ',
    group([
      $first,
      @rest ? (',', indent([line(), join_docs([',', line()], @rest)])) : (),
    ]),
  ];
}

# Children strictly between the first $open and the last $close token.
sub inside($n, $open, $close) {
  my @kids = kids($n);
  my ($from) = grep { is_tok($kids[$_], $open) } 0 .. $#kids;
  my ($to) = grep { is_tok($kids[$_], $close) } reverse 0 .. $#kids;
  return if !defined $from || !defined $to || $to <= $from;
  return @kids[$from + 1 .. $to - 1];
}

sub delimited($self, $n, %opt) {
  my ($open, $close, %style) =
    $n->type eq 'anonymous_hash_expression'
      ? ('{', '}', spaced => $self->{bracket_spacing})
      : ('[', ']');
  my @kids = kids($n);
  my $prefix = '';
  # `+{` and friends: keep whatever precedes the delimiter
  while (@kids && !is_tok($kids[0], $open)) {
    $prefix .= shift(@kids)->text;
  }
  my @inner = inside($n, $open, $close);
  my $block_like = $open eq '{' && _block_like_braces(\@inner);
  # [qw(...)] is one literal to the reader: an array ref of words
  my $words =
    $open eq '[' && @inner == 1 && $inner[0]->type eq 'quoted_word_list';
  return [$prefix, '[', $self->word_list($inner[0], break => 1), ']']
    if $words && $opt{break} && _qw_parts($inner[0]);
  return [
    $prefix,
    $self->list_doc(
      $open,
      $close,
      \@inner,
      %style,
      trailing_comma => !$block_like,
      break => $open eq '{' && _written_broken($kids[0], \@inner),
      hug => $words,
      %opt,
    ),
  ];
}

# As Prettier's objects: a hash written with a line break after its opening
# delimiter stays broken, so that one key per line, kept for small diffs,
# is not undone when the keys would fit on one line
sub _written_broken($open, $inner) {
  return @$inner && $inner->[0]->start_row > $open->start_row;
}

# qw(...) as Prettier's arrays of numbers: on one line if it fits, else
# filled, as many words per line as fit, the closing delimiter on a line of
# its own. Perl splits the words at any run of whitespace, and reads a `#`
# among them as a word.
sub word_list($self, $n, %opt) {
  my $qw = _qw_parts($n) // return $self->leaf_text($n);
  my ($head, $close, $words) = @$qw{qw(head close words)};
  return "$head$close" if !@$words;
  return group(
    [
      $head,
      indent([softline(), fill(@{join_docs(line(), @$words)})]),
      softline(),
      $close,
    ],
    break => !!$opt{break},
  );
}

$PRINTER{quoted_word_list} = sub ($self, $n) { $self->word_list($n) };

# `qw` with its delimiters and words; undef for one to keep as written
sub _qw_parts($n) {
  my (undef, $open, @rest) = kids($n);
  my $close = pop @rest;
  return undef
    if !$close ||
      $close->is_named ||
      grep { $_->type ne 'string_content' } @rest;
  # `qw #...`: a comment, the delimiter follows on a later line
  return undef if $open->is_named;
  my $text = $n->text;
  my $from = $n->start_char;
  my $inner = substr $text,
    $open->end_char - $from,
    $close->start_char - $open->end_char;
  # Perl's own whitespace (isSPACE); any other character belongs to a word
  my @words = grep { length } split /[ \t\n\x0B\f\r]+/, $inner;
  # qw(a\ ) must not become qw(a\), where `\)` escapes the delimiter
  return undef if @words && $words[-1] =~ /(?<!\\)(?:\\\\)*\\\z/;
  return {
    # qw xa bx: a word character as delimiter needs the space
    head => 'qw' . ($open->text =~ /\w/ ? ' ' : '') . $open->text,
    close => $close->text,
    words => \@words,
  };
}

$PRINTER{anonymous_array_expression} = sub ($self, $n) { $self->delimited($n) };
$PRINTER{anonymous_hash_expression} = sub ($self, $n) { $self->delimited($n) };

my %HUGS_PARENS = map { $_ => 1 } qw(
  binary_expression lowprec_logical_expression equality_expression
  relational_expression conditional_expression function_call_expression
  method_call_expression anonymous_array_expression anonymous_hash_expression
  anonymous_subroutine_expression
);

$PRINTER{parenthesized_expression} = sub ($self, $n) {
  my @inner = inside($n, '(', ')');
  my $is_list = grep { $_->type eq 'list_expression' } @inner;
  # Grouping parentheses hug an operator chain or what delimits itself
  return ['(', $self->fmt($inner[0]), ')']
    if @inner == 1 && ($HUGS_PARENS{$inner[0]->type} || _is_call($inner[0]));
  # A list of pairs is a hash's
  my $pairs = grep {
    $_->type eq 'list_expression' && grep { is_tok($_, '=>') } kids($_)
  } @inner;
  return $self->list_doc(
    '(',
    ')',
    \@inner,
    trailing_comma => $is_list,
    hug => 1,
    break => $pairs && _written_broken((kids($n))[0], \@inner),
  );
};

$PRINTER{signature} = sub ($self, $n) {
  return $self->list_doc('(', ')', [inside($n, '(', ')')], trailing_comma => 1);
};

# --- calls -------------------------------------------------------------------

sub _args($self, $n) {
  my @inner = inside($n, '(', ')');
  return $self->list_doc('(', ')', \@inner, trailing_comma => 1, hug => 1);
}

$PRINTER{coderef_call_expression} = sub ($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if !grep { is_tok($_, '(') } @kids;
  my @head;
  push @head, shift @kids while @kids && !is_tok($kids[0], '(');
  return [(map { $self->fmt($_) } @head), $self->_args($n)];
};

$PRINTER{function_call_expression} = sub ($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if !grep { is_tok($_, '(') } @kids;
  my @head;
  push @head, shift @kids while @kids && !is_tok($kids[0], '(');
  die { unformattable => 'comment in call head' }
    if grep { $_->type eq 'comment' } @head;
  return [(map { $self->generic_or_text($_) } @head), $self->_args($n)];
};

# lc(...): the parentheses break like a call's. Without a trailing comma:
# these take one argument. A filetest's parentheses only group, and mislead:
# -f($y) . 'z' is -f($y . 'z'). As Prettier turns typeof(x) into typeof x,
# they are dropped around a plain operand; others keep them, apart from the
# operator.
$PRINTER{func1op_call_expression} = sub ($self, $n) {
  my ($op) = kids($n);
  return $self->generic($n) if !_in_parens($n);
  my $plain = _plain_filetest_operand($n);
  return [$op->text, ' ', $self->fmt($plain)] if $plain;
  return [
    $op->text,
    $op->type eq '-x' ? ' ' : '',
    $self->list_doc('(', ')', [inside($n, '(', ')')], hug => 1),
  ];
};

# lc(...), -f(...): a named operator with its operand in parentheses
sub _in_parens($n) {
  my (undef, $open, @rest) = kids($n);
  return $open && is_tok($open, '(') && is_tok($rest[-1] // $open, ')');
}

my %PLAIN_OPERAND = map { $_ => 1 } qw(
  scalar string_literal interpolated_string_literal filehandle
);

# -f($x), -d($h{dir}), -e("a"), -t(STDIN): the operand, which reads the
# same without the parentheses
sub _plain_filetest_operand($n) {
  my ($op, @inner) = grep { !is_tok($_, '(') && !is_tok($_, ')') } kids($n);
  return undef
    if $op->type ne '-x' || @inner != 1 || _tighter_operator_follows($n);
  my $operand = $inner[0];
  my $base = $operand;
  $base = (kids($base))[0]
    while $base->type =~ /\A(?:hash|array)_element_expression\z/;
  return $operand
    if $PLAIN_OPERAND{$base->type} ||
      $base->type eq 'container_variable' &&
        $operand->type =~ /_element_expression\z/ ||
      $base->type eq 'bareword' && $base->text =~ /\A[A-Z_][A-Z0-9_]*\z/;
  return undef;
}

# Operators binding tighter than a filetest: perl takes what follows them
# into the operand, -f($y) . 'z' is -f($y . 'z'), where the grammar reads
# (-f $y) . 'z'. Without the parentheses it would read the other, so the
# next run would lay out another tree.
my %BINDS_TIGHTER = map { $_ => 1 } qw(** =~ !~ * / % x + - . << >>);

sub _tighter_operator_follows($n) {
  for (my $x = $n; my $parent = $x->parent; $x = $parent) {
    my ($next) = grep {
      $_->start_char >= $x->end_char && $_->type ne 'comment'
    } kids($parent);
    return !$next->is_named && $BINDS_TIGHTER{$next->text} if $next;
  }
  return !!0;
}

# f(...), and lc(...) with parentheses
sub _is_call($n) {
  my $t = $n->type;
  return $t eq 'function_call_expression' if $t ne 'func1op_call_expression';
  return _in_parens($n) && !_plain_filetest_operand($n);
}

sub generic_or_text($self, $n) {
  return $n->child_count ? $self->generic($n) : $n->text;
}

my %IN_LIST = map { $_ => 1 } qw(
  function_call_expression method_call_expression list_expression
  parenthesized_expression anonymous_array_expression
);

# `name LIST` without parentheses (print, die, push, has, ...).
$PRINTER{ambiguous_function_call_expression} = sub ($self, $n) {
  my @kids = kids($n);
  return $self->stages($n) if _is_stage($n);
  # No filehandle: the hash prints it as what perl reads
  splice @kids, 1, 1 if _modulus($n);
  my $name = shift @kids;
  # like(dies {...}, qr//): what follows the block are items of the
  # enclosing list, so they line up with it
  my $parent = $n->parent;
  my $in_list = $parent && $IN_LIST{$parent->type};
  return $self->bare_list_doc(
    $self->generic_or_text($name),
    \@kids,
    in_list => $in_list,
  );
};

# Method chains. Up to two calls (three after a short receiver such as
# $self or a class name) stay on one line; longer chains that do not fit
# put each ->call on its own line.
$PRINTER{method_call_expression} = sub ($self, $n) {
  my @segs;
  my $head = $n;
  while ($head->type eq 'method_call_expression') {
    my @kids = kids($head);
    # Comments among the arguments are the argument list's; others, as in
    # `$x # c\n->m`, are not placed
    for my $k (@kids) {
      last if is_tok($k, '(');
      return $self->generic($n) if $k->type eq 'comment';
    }
    my $inv = shift @kids;
    my $arrow = shift @kids;
    my $method = shift @kids;
    my $seg = ['->', $self->generic_or_text($method)];
    push @$seg, $self->_args($head) if @kids;
    unshift @segs, { doc => $seg, args => [inside($head, '(', ')')] };
    $head = $inv;
  }
  my $head_doc = $self->fmt($head);
  my $short = _short_receiver($head);
  my @seg_docs = map { $_->{doc} } @segs;
  my $one_line = [$head_doc, @seg_docs];
  return group($one_line) if @segs <= ($short ? 3 : 2);

  my @rest = @seg_docs;
  my @merged = $short ? (shift @rest) : ();
  my $expanded = [
    $head_doc,
    @merged,
    indent([hardline(), join_docs(hardline(), @rest)]),
  ];
  my $complex_args =
    grep { grep { !_simple_argument($_) } @{$_->{args}} } @segs;
  return group($expanded) if $complex_args;
  return conditional_group($one_line, $expanded);
};

# As Prettier's isSimpleCallArgument: literals and variables, a few levels
# of containers and calls around them, and member access at any depth
my %SIMPLE_LEAF = map { $_ => 1 } qw(
  comment autoquoted_bareword varname package method function
);
my %SIMPLE_CONTAINER = map { $_ => 1 } qw(
  anonymous_array_expression anonymous_hash_expression list_expression
  function_call_expression method_call_expression
  ambiguous_function_call_expression
);
my %MEMBER = map { $_ => 1 } qw(
  array_deref_expression hash_deref_expression scalar_deref_expression
  array_element_expression hash_element_expression container_variable array hash
  glob
);

sub _simple_argument($n, $depth = 0) {
  my $t = $n->type;
  return !!1 if !$n->is_named || $SHORT{$t} || $SIMPLE_LEAF{$t};
  return !grep { !_simple_argument($_, $depth) } kids($n) if $MEMBER{$t};
  return !!0 if !($SIMPLE_CONTAINER{$t} || _is_call($n)) || $depth > 2;
  return !grep { !_simple_argument($_, $depth + 1) } kids($n);
}

# --- operators -------------------------------------------------------------

sub _operator($n) {
  my ($op) = grep { !$_->is_named } kids($n);
  return $op ? $op->text : '';
}

# Operands and operators of a chain of one precedence level. A comment
# goes after the operand on its line, or before the next operand when on a
# line of its own.
sub _flatten_binary($self, $n, $level, $out) {
  my ($l, @rest) = kids($n);
  my @comments = grep { $_->type eq 'comment' } @rest;
  my ($op, $r) = grep { $_->type ne 'comment' } @rest;
  if (
    ($l->type eq 'binary_expression' ||
      $l->type eq 'lowprec_logical_expression') &&
    ($PRECEDENCE{_operator($l)} // -1) == $level
  ) {
    $self->_flatten_binary($l, $level, $out);
  } else {
    push @$out, $self->fmt($l);
  }
  my @leading;
  for my $c (@comments) {
    if ($c->start_row == last_row($l)) {
      $out->[-1] = [$out->[-1], line_suffix(' ' . $c->text), break_parent()];
    } else {
      push @leading, $c->text, hardline();
    }
  }
  push @$out, $op->text, [@leading, $self->fmt($r)];
}

# my $ok = eval { ... }: the node's last token closes an eval or do block
sub _ends_in_block($n) {
  while ($n) {
    return !!1 if $n->type =~ /^(?:eval|do)_expression$/;
    $n = (kids($n))[-1];
  }
  return !!0;
}

# a && b && c: one group, broken after each operator.
# A pair's value, which item_doc indents below its key
sub _after_fat_comma($n) {
  my $before;
  for my $k (kids($n->parent)) {
    last if $k->start_char == $n->start_char;
    $before = $k if $k->type ne 'comment';
  }
  return $before && is_tok($before, '=>');
}

# 1.0.0 is a v-string to perl, "\1\0\0"; the grammar reads numbers joined
# by `.`. A space would make them that.
sub _v_string($left, $dot, $right) {
  return (
    $left->end_char == $dot->start_char &&
    $dot->end_char == $right->start_char &&
    $left->text =~ /\d\z/ &&
    $right->text =~ /\A\d/
  );
}

# `print $fh -1` prints -1 to $fh: perl takes a variable followed by a sign
# that hugs its operand for a filehandle. The grammar reads a difference,
# which `$fh - 1` would be.
my %TAKES_FILEHANDLE = map { $_ => 1 } qw(print printf say exec system);

sub _filehandle_and_sign($n, $left, $op, $right) {
  return !!0
    if $op->text !~ /\A[-+]\z/ ||
      $left->end_char == $op->start_char ||
      $op->end_char != $right->start_char ||
      $left->type !~ /\A(?:scalar|container_variable)\z/;
  my $call = $n->parent // return !!0;
  my $first = $n;
  if ($call->type eq 'list_expression') {
    return !!0
      if (grep { $_->is_named } $call->child_nodes)[0]->start_char !=
        $n->start_char;
    $first = $call;
    $call = $call->parent // return !!0;
  }
  return !!0 if $call->type !~ /function_call_expression\z/;
  my ($function, $arg) = grep { $_->is_named } $call->child_nodes;
  return (
    $function->type eq 'function' &&
    $TAKES_FILEHANDLE{$function->text} &&
    $arg->start_char == $first->start_char
  );
}

# `print $x %2` prints $x % 2: perl takes the variable for a filehandle
# only when a name follows the %, as in `print $fh %h`. The grammar reads a
# filehandle and the hash %2 or %$y, also with a space after the %.
# The variable and that hash, else empty.
sub _modulus($call) {
  my ($function, $object, $first) = kids($call);
  return
    if !$first ||
      $object->type ne 'indirect_object' ||
      !$TAKES_FILEHANDLE{$function->text};
  ($first) = grep { $_->is_named } kids($first)
    if $first->type eq 'list_expression';
  my @dividend = kids($object);
  return
    if @dividend != 1 ||
      $dividend[0]->type ne 'scalar' ||
      $first->type ne 'hash' ||
      (kids($first))[1]->text !~ /\A(?:\d+|\$\w+)\z/;
  return ($dividend[0], $first);
}

$PRINTER{hash} = sub ($self, $n) {
  my $call = $n->parent;
  $call = $call->parent if $call->type eq 'list_expression';
  my ($dividend, $hash) =
    $call->type eq 'ambiguous_function_call_expression' ? _modulus($call) : ();
  return $self->generic($n) if !$hash || $hash->start_char != $n->start_char;
  return [$self->fmt($dividend), ' % ', $self->fmt((kids($n))[1])];
};

my %BINARY = map { $_ => 1 } qw(
  binary_expression lowprec_logical_expression equality_expression
  relational_expression
);
my %LOGICAL = map { $_ => 1 } qw(|| // && or and xor);

# Prettier tells logical from other binary operators by node type, and
# parentheses are no node to it
sub _chain_kind($n) {
  ($n) = grep { $_->type ne 'comment' } inside($n, '(', ')')
    while $n && $n->type eq 'parenthesized_expression';
  return undef if !$n || !$PRECEDENCE{_operator($n)} || !$BINARY{$n->type};
  return $LOGICAL{_operator($n)} ? 'logical' : 'binary';
}

# Neither part of a chain of its kind nor, if logical, a condition, which
# Prettier breaks as a whole, as it does around a comment
sub _lone_operator($n) {
  return !!0 if grep { $_->type eq 'comment' } kids($n);
  my $kind = _chain_kind($n);
  my $parent = $n->parent;
  $parent = $parent->parent
    while $parent && $parent->type eq 'parenthesized_expression';
  return !!0
    if $kind eq 'logical' &&
      $parent &&
      $parent->type =~ /^(?:conditional_statement|elsif|loop_statement)$/;
  my ($left, $right) = grep { $_->is_named } kids($n);
  my @neighbours = map { _chain_kind($_) // '' } $parent, $left, $right;
  return !grep { $_ eq $kind } @neighbours;
}

sub binary($self, $n) {
  my @kids = grep { $_->type ne 'comment' } kids($n);
  return $self->generic($n) if @kids != 3;
  my $op = $kids[1]->text;
  return $n->text if $op eq '.' && _v_string(@kids);
  return $n->text if _filehandle_and_sign($n, @kids);
  my $level = $PRECEDENCE{$op};
  return $self->generic($n) if !defined $level;
  return [$self->fmt($kids[0]), " $op ", $self->fmt($kids[2])]
    if _multiline_literal($kids[2]);
  my @flat;
  $self->_flatten_binary($n, $level, \@flat);
  my $first = shift @flat;
  # eval { ... } or do { ... }: the block ends its line anyway
  if (@flat == 2 && _ends_in_block($kids[0]) && will_break($first)) {
    return [$first, " $flat[0] ", $flat[1]];
  }
  my @rest;
  while (@flat) {
    my ($o, $operand) = splice @flat, 0, 2;
    push @rest, " $o", line(), $operand;
  }
  # As Prettier's printBinaryishExpression: a lone operator keeps its right
  # operand on the line where a broken left operand closes, `}) || [];`
  @rest = group([@rest]) if _lone_operator($n);
  my $parent = $n->parent;
  my $returned = _returned_by($n);
  # Where the chain gets its own indentation, its operands align
  my $no_indent =
    $parent &&
    ($parent->type =~
      /^(?:assignment_expression|conditional_statement|elsif|loop_statement)$/ ||
      _after_fat_comma($n) ||
      $returned);
  my $chain = group([$first, $no_indent ? @rest : indent(\@rest)]);
  # As Prettier's return of a binary expression. After a comment, the
  # return puts it between parentheses itself.
  return $returned && !_return_commented($returned)
    ? group([
      if_break('('),
      indent([softline(), $chain]),
      softline(),
      if_break(')'),
    ])
    : $chain;
}

$PRINTER{$_} = \&binary for keys %BINARY;

my %BREAKS_ITSELF = map { $_ => 1 } qw(
  anonymous_hash_expression anonymous_array_expression
  anonymous_subroutine_expression function_call_expression
  method_call_expression parenthesized_expression map_grep_expression
  sort_expression do_expression eval_expression
  ambiguous_function_call_expression string_literal interpolated_string_literal
  quoted_word_list
);

# As Prettier: a condition that is no operator chain stays beside the
# operator, $x = $ok\n  ? ...\n  : .... Not one with comments: that is
# printed token by token, without this layout
sub _breaks_itself($n) {
  return !!1 if $BREAKS_ITSELF{$n->type} || _is_call($n);
  return !!0 if $n->type ne 'conditional_expression';
  my ($condition, @rest) = kids($n);
  return !$BINARY{$condition->type} && !grep { $_->type eq 'comment' } @rest;
}

# lhs = rhs. Values that break in their own way (calls, literals) follow
# the operator; anything else moves below it when it does not fit.
$PRINTER{assignment_expression} = sub ($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if @kids != 3;
  my ($l, $op, $r) = @kids;
  # Prettier rarely breaks the left side; Perl's are short lists at most
  my $lhs = flat_doc($self->fmt($l));
  my $rhs = $self->fmt($r);
  # As Prettier's template literals: what starts a literal over several
  # lines stays beside the operator, its lines stay where they are
  return [$lhs, ' ', $op->text, ' ', $rhs] if _starts_multiline_literal($r);
  return group([$lhs, ' ', $op->text, group(indent([line(), $rhs]))])
    if !_breaks_itself($r);
  # Prettier's "fluid" layout: break after the operator only if not even
  # the first line of the value fits beside it.
  my $id = group_id();
  my $fluid = group([
    $lhs,
    ' ',
    $op->text,
    group(indent(line()), id => $id),
    indent_if_break($rhs, $id),
  ]);
  # map { short } LIST: on a line of its own rather than its block broken
  # around one short line. Chained stages break like a call chain instead.
  return $fluid
    if !_is_stage($r) || _feeds_on_stage($r) || will_break([$lhs, $rhs]);
  return conditional_group(
    [$lhs, ' ', $op->text, ' ', $rhs],
    [$lhs, ' ', $op->text, indent([hardline(measured => 1), flat_doc($rhs)])],
    $fluid,
  );
};

# A chain of conditionals breaks as a whole, each nested one indented
# below the `:` it follows (Prettier 3.1+).
$PRINTER{conditional_expression} = sub ($self, $n) {
  group($self->_conditional_parts($n));
};

sub _conditional_parts($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if @kids != 5;
  my ($c, undef, $a, undef, $b) = @kids;
  my $chained =
    $b->type eq 'conditional_expression' &&
    !grep { $_->type eq 'comment' } kids($b);
  my $else = $chained ? $self->_conditional_parts($b) : $self->fmt($b);
  return [
    $self->fmt($c),
    indent([line(), '? ', $self->fmt($a), line(), ': ', $else]),
  ];
}

# EXPR if COND: the modifier moves to the next line when it does not fit.
sub postfix($self, $n) {
  my @all = kids($n);
  my @kids = grep { $_->type ne 'comment' } @all;
  return $self->generic($n) if @kids != 3;
  my ($e, $kw, $c) = @kids;
  my $expr = $self->fmt($e);
  # `$x = $y  ## no critic (...)` before `if`: the comment stays on the
  # expression's line, where Perl::Critic applies it; the modifier follows
  my @comments = grep { $_->type eq 'comment' } @all;
  if (@comments) {
    die { unformattable => 'comment after the modifier' }
      if grep { $_->start_char > $kw->start_char } @comments;
    my @after = map {
      $_->start_row == last_row($e)
        ? line_suffix(' ' . $_->text)
        : indent([hardline(), $_->text])
    } @comments;
    return [
      $expr,
      @after,
      break_parent(),
      indent([hardline(), $kw->text, ' ', $self->fmt($c)]),
    ];
  }
  # f($_) for LIST: the list breaks like one after a name
  my $modifier =
    $kw->text =~ /^for(?:each)?$/
      ? $self->bare_list_doc($kw->text, [$c])
      : [$kw->text, ' ', $self->fmt($c)];
  return group([$expr, indent([line(), $modifier])]) if !_ends_in_list($e);
  my $below = [$expr, group(indent([hardline(), $modifier]))];
  # A modifier that must break goes below, as when it breaks for its length
  return conditional_group($below, [$expr, ' ', $modifier])
    if will_break($modifier);
  # foo(sub {\n ...\n}) if COND: the modifier follows the closing line, also
  # when the list breaks for its length. After anything else it goes below.
  return conditional_group([$expr, ' ', $modifier], $below, [
    $expr,
    ' ',
    $modifier,
  ]);
}

sub _short_receiver($head) {
  return (
    ($head->type eq 'scalar' && length($head->text) <= 5) ||
    $head->type =~ /^(?:bareword|package|function)$/
  );
}

# The statement ends in a list or block: itself, assigned, returned or as
# the last argument of a name. Not when an operator chain or a method chain
# too long for one line breaks before: there the modifier would hide at the
# end of the last line.
sub _ends_in_list($n) {
  while (
    $n->type =~
    /^(?:assignment|return|ambiguous_function_call|list)_expression$/
  ) {
    # return (...)
    return !!1
      if $n->type eq 'return_expression' &&
        (_return_commented($n) || grep { _returned_by($_) } _return_value($n));
    $n = (kids($n))[-1];
  }
  my $t = $n->type;
  return !!1
    if _is_call($n) ||
      $t eq 'quoted_word_list' ||
      $t =~
        /^(?:anonymous_(?:hash|array|subroutine)|coderef_call|parenthesized|do|eval)_expression$/;
  return !!0 if $t ne 'method_call_expression' || !is_tok((kids($n))[-1], ')');
  my $calls = 0;
  for (; $n->type eq 'method_call_expression'; $n = (kids($n))[0]) {
    $calls++;
  }
  return $calls <= (_short_receiver($n) ? 3 : 2);
}

$PRINTER{postfix_conditional_expression} = \&postfix;
$PRINTER{postfix_loop_expression} = \&postfix;
$PRINTER{postfix_for_expression} = \&postfix;

# `return (`, as Prettier: always when a comment leads the value; around an
# operator chain alone when it breaks. `return (LIST)` is `return LIST`;
# `return A or B` is `(return A) or B`, so `or`/`and` are no value of
# `return`, also to the grammar.
$PRINTER{return_expression} = sub ($self, $n) {
  my @value = _return_value($n);
  return 'return' if !@value;
  if (_return_commented($n)) {
    return $self->generic($n) if $value[0]->type ne 'comment';
    return [
      'return ',
      $self->list_doc(
        '(',
        ')',
        \@value,
        break => !!1,
        trailing_comma => !!grep { $_->type eq 'list_expression' } @value,
      ),
    ];
  }
  return ['return ', $self->fmt($value[0])] if _returned_by($value[0]);
  return $self->bare_list_doc('return', \@value);
};

# What `return` returns. Without the parentheses that perlier puts around
# it, so that they come and go with the line breaks.
sub _return_value($ret) {
  my (undef, @value) = kids($ret);
  return @value if @value != 1 || $value[0]->type ne 'parenthesized_expression';
  my @inner = inside($value[0], '(', ')');
  my @code = grep { $_->type ne 'comment' } @inner;
  return @inner
    if @inner &&
      ($inner[0]->type eq 'comment' || (@code == 1 && $CHAIN{$code[0]->type}));
  return @value;
}

sub _return_commented($ret) {
  return !!grep { $_->type eq 'comment' } _return_value($ret);
}

# The `return` of an operator chain that is its whole value
sub _returned_by($n) {
  return undef if !$CHAIN{$n->type};
  my $ret = $n->parent // return undef;
  $ret = $ret->parent // return undef
    if $ret->type eq 'parenthesized_expression';
  return undef if $ret->type ne 'return_expression';
  my @code = grep { $_->type ne 'comment' } _return_value($ret);
  return @code == 1 && $code[0]->start_char == $n->start_char ? $ret : undef;
}

$PRINTER{expression_statement} = sub ($self, $n) {
  return [map { $self->fmt($_) } kids($n)];
};

# --- declarations and control flow -----------------------------------------

# Signature (or prototype) and attributes after `sub`/`sub NAME`.
sub _sub_parts($self, $n, $mode, %opt) {
  my @out;
  my $gap = ' ';
  for my $k (kids($n)) {
    my $t = $k->type;
    if    ($t eq 'block')     { push @out, ' ', $self->block($k, $mode, %opt) }
    elsif ($t eq 'signature') {
      # A hugged sub keeps its signature on the line, like Prettier's
      # parameters of a hugged function: if it does not fit, nothing is hugged.
      push @out, $gap, $opt{break} ? flat_doc($self->fmt($k)) : $self->fmt($k);
    }
    elsif (!@out && !$k->is_named) { push @out, $k->text }    # sub, method
    elsif (is_tok($k, ':'))   { push @out, ' :' }
    elsif (is_tok($k, ';'))   { push @out, ';' }    # sub f($$);
    elsif ($t eq 'attrlist')  { push @out, $k->text }
    else                      { push @out, $gap, $self->fmt($k) }
    # As Prettier's function add(x) and function (x): the parameters of a
    # named sub follow its name, those of an anonymous one a space
    $gap = $t eq 'bareword' ? '' : ' ';
  }
  return \@out;
}

sub anon_sub($self, $n, %opt) {
  return $self->_sub_parts($n, 'flat_ok', %opt);
}

$PRINTER{anonymous_subroutine_expression} = sub ($self, $n) {
  $self->anon_sub($n);
};
$PRINTER{subroutine_declaration_statement} = sub ($self, $n) {
  return $self->_sub_parts($n, 'always');
};
$PRINTER{method_declaration_statement} =
  $PRINTER{subroutine_declaration_statement};
$PRINTER{anonymous_method_expression} =
  $PRINTER{anonymous_subroutine_expression};

# if/unless/elsif/else: `} elsif (...) {` and `} else {` cuddled.
sub _conditional($self, $n) {
  my @out;
  my @kids = kids($n);
  while (my $k = shift @kids) {
    my $t = $k->type;
    if (is_tok($k, '(')) {
      my @cond;
      push @cond, shift @kids while @kids && !is_tok($kids[0], ')');
      shift @kids;
      die { unformattable => 'condition' } if @cond != 1;
      push @out,
        ' ',
        group([
          '(',
          indent([softline(), $self->fmt($cond[0])]),
          softline(),
          ')',
        ]);
    } elsif ($t eq 'block') {
      push @out, ' ', $self->block($k, 'always');
    } elsif ($k->is_named && ($t eq 'elsif' || $t eq 'else')) {
      push @out, ' ', $self->_conditional($k);
    } elsif (!$k->is_named) {
      push @out, $k->text;
    } else {
      die { unformattable => "unexpected $t in if" };
    }
  }
  return \@out;
}
$PRINTER{conditional_statement} = \&_conditional;
$PRINTER{elsif} = \&_conditional;
$PRINTER{else} = \&_conditional;

$PRINTER{loop_statement} = \&_conditional;

# for my $x (LIST) {...}: the list breaks like a call's arguments. The
# variables of `for my ($k, $v) (%h)` stay on the line.
$PRINTER{for_statement} = sub ($self, $n) {
  my @kids = kids($n);
  my ($open) = grep { is_tok($kids[$_], '(') } reverse 0 .. $#kids;
  my ($close) = grep { is_tok($kids[$_], ')') } reverse 0 .. $#kids;
  return $self->generic($n)
    if !defined $open ||
      $close < $open ||
      $kids[-1]->type ne 'block' ||
      grep { $_->type eq 'comment' } @kids[0 .. $open];
  my $head = '';
  for my $k (@kids[0 .. $open - 1]) {
    my $tight =
      $head eq '' || $head =~ /\($/ || is_tok($k, ',') || is_tok($k, ')');
    $head .= ($tight ? '' : ' ') . $k->text;
  }
  return [
    $head,
    ' ',
    $self->list_doc(
      '(',
      ')',
      [@kids[$open + 1 .. $close - 1]],
      trailing_comma => 1,
      hug => 1,
    ),
    ' ',
    $self->block($kids[-1], 'always'),
  ];
};

$PRINTER{map_grep_expression} = sub ($self, $n) {
  return $self->generic($n) if !_is_stage($n);
  return $self->stages($n);
};
$PRINTER{sort_expression} = $PRINTER{map_grep_expression};

sub _kw_block($self, $n) {
  my @kids = kids($n);
  return $self->generic($n) if @kids != 2 || $kids[1]->type ne 'block';
  return [$kids[0]->text, ' ', $self->block($kids[1], 'flat_ok')];
}
$PRINTER{do_expression} = \&_kw_block;
$PRINTER{eval_expression} = \&_kw_block;

# use Module VERSION LIST;
$PRINTER{use_statement} = sub ($self, $n) {
  my @list = grep { !is_tok($_, ';') } kids($n);
  my @head = splice @list, 0, 2;
  # A version follows the module without a comma, a list's first item with one
  push @head, shift @list
    if @list &&
      $list[0]->type =~ /^(?:number|version)$/ &&
      !(@list > 1 && is_tok($list[1], ','));
  my $head = join ' ', map { $_->text } @head;
  return [$head, ';'] if !@list;
  return [$self->bare_list_doc($head, \@list), ';'];
};

# my ($a, @b): the list breaks like any other.
$PRINTER{variable_declaration} = sub ($self, $n) {
  my @kids = kids($n);
  # my ($x) :shared: attributes are rare enough for generic printing
  return $self->generic($n)
    if !grep { is_tok($_, '(') } @kids or !is_tok($kids[-1], ')');
  my @head;
  push @head, (shift @kids)->text while @kids && !is_tok($kids[0], '(');
  return [
    join(' ', @head),
    ' ',
    $self->list_doc('(', ')', [inside($n, '(', ')')], trailing_comma => 1),
  ];
};

1;
