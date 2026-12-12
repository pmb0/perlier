#!/usr/bin/env perl
# Before/after excerpts from the corpus as Markdown, to see what perlier
# does to real code:
#   perl xt/showcase.pl                 corpus as written -> perlier now
#   perl xt/showcase.pl --since REV     perlier at REV -> perlier now
# Options: --max N (excerpts, default 15), --lines N (longest excerpt, 14).
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);
use FindBin;
use File::Find;
use File::Path qw(make_path);
use File::Temp qw(tempdir);
use Getopt::Long;
use IPC::Run3 qw(run3);

my %opt = (max => 15, lines => 14);
GetOptions(\%opt, 'since=s', 'max=i', 'lines=i') or
  die "usage: $0 [--since REV] [--max N] [--lines N]\n";

my $root = "$FindBin::RealBin/..";
my @files;
find(
  sub {
    push @files, $File::Find::name =~ s{^\Q$root\E/corpus/}{}r if /\.p[ml]\z/;
  },
  "$root/corpus",
);
@files = sort @files;

my $tmp = tempdir(CLEANUP => 1);
my $new = format_all(["$root/lib", "$root/blib/arch"], "$tmp/new");
my $old = $opt{since}
  ? format_all(checkout($opt{since}), "$tmp/old")
  : "$root/corpus";

my @excerpts;
for my $f (@files) {
  push @excerpts, map { { file => $f, %$_ } } hunks("$old/$f", "$new/$f");
}
# The ones that change the shape of the code, not only its spacing
@excerpts = grep {
  $_->{old} ne $_->{new} && $_->{old} =~ tr/\n// != $_->{new} =~ tr/\n//
} @excerpts;
@excerpts = grep {
  ($_->{old} =~ tr/\n//) <= $opt{lines} && ($_->{new} =~ tr/\n//) <= $opt{lines}
} @excerpts;
my $total = @excerpts;
# Spread over the corpus instead of the first files only
my $step = @excerpts > $opt{max} ? @excerpts / $opt{max} : 1;
@excerpts = map { $excerpts[int($_ * $step)] } 0 ..
  ($opt{max} < @excerpts ? $opt{max} : @excerpts) - 1;

my $from = $opt{since} ? "perlier at `$opt{since}`" : 'the corpus as written';
say "# perlier: before / after\n";
say "From $from to perlier now. $total excerpts change the shape of the code; ",
  scalar(@excerpts),
  " shown.\n";
for my $e (@excerpts) {
  say "## $e->{file}\n";
  say "```perl\n# before\n$e->{old}```\n";
  say "```perl\n# after\n$e->{new}```\n";
}

# perlier as of $rev, built (a revision with Build.PL)
sub checkout ($rev) {
  my $dir = "$tmp/rev";
  make_path($dir);
  run(['git', '-C', $root, 'archive', '-o', "$tmp/rev.tar", $rev]);
  run(['tar', '-x', '-C', $dir, '-f', "$tmp/rev.tar"]);
  run(['sh', '-c', 'cd "$1" && "$2" Build.PL && ./Build', 'sh', $dir, $^X]);
  return ["$dir/blib/lib", "$dir/blib/arch"];
}

# Formats the corpus with the perlier in @$inc (unverified) into $out
sub format_all ($inc, $out) {
  my $script = <<~'PERL';
    use v5.26;
    use warnings;
    use feature qw(signatures);
    no warnings qw(experimental::signatures);
    use File::Path qw(make_path);
    use File::Basename qw(dirname);
    use Perlier;
    my ($root, $out, @files) = @ARGV;
    my $p = Perlier->new(verify => 0);
    for my $f (@files) {
      my $bytes = do { open my $fh, '<:raw', "$root/corpus/$f" or die; local $/; <$fh> };
      make_path(dirname("$out/$f"));
      open my $fh, '>:raw', "$out/$f" or die;
      print {$fh} $p->format_source($bytes)->output;
    }
    PERL
  run([$^X, (map { "-I$_" } @$inc), '-e', $script, $root, $out, @files]);
  return $out;
}

# Changed regions of two files: [{old, new}], each with one line of context
sub hunks ($a, $b) {
  run3 ['diff', '-U1', $a, $b], undef, \my $diff, \my $err;
  my @out;
  for my $hunk (split /^@@[^\n]*\n/m, $diff) {
    next if $hunk =~ /\A---/;
    my ($old, $new) = ('', '');
    for my $line (split /\n/, $hunk) {
      my ($mark, $text) = $line =~ /\A(.)(.*)\z/s or next;
      $old .= "$text\n" if $mark ne '+';
      $new .= "$text\n" if $mark ne '-';
    }
    push @out, { old => $old, new => $new };
  }
  return @out;
}

sub run ($cmd) {
  run3 $cmd, undef, \my $out, \my $err;
  die "@$cmd[0..1]: $err" if $?;
  return $out;
}
