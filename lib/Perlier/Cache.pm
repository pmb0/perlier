package Perlier::Cache;
use v5.26;
use warnings;
use feature qw(signatures);
no warnings qw(experimental::signatures);

# Which file contents are already formatted: their output is their input.
# That depends on the bytes, the layout options and perlier's code alone,
# not on the path, the time or other files, so entries are digests of
# contents. Renames, branch switches and fresh clones keep their hits, and
# a stale entry cannot exist: changed bytes are other bytes. Only fixed
# points are kept; a file perlier changes or refuses is formatted each time.
#
# One file per profile (perlier's code and options), of 32-byte SHA-256
# digests with the day each was last used. Writers merge with what is on
# disk and rename into place, so parallel runs lose at most some entries.
# A cache that fails only costs time.

use Digest::SHA ();
use File::Spec;
use File::Temp ();

my $MAGIC = "perlier-cache 1\n";
my $RECORD = 36;
my $KEEP_DAYS = 30;

sub new ($class, %arg) {
  return bless {
    dir => $arg{dir},
    warn_on_failure => $arg{warn_on_failure},
    today => int(time / 86400),
    entries => {},
  }, $class;
}

# Where a user's caches go
sub default_dir ($class) {
  my $home = $ENV{HOME} || ($^O eq 'MSWin32' ? $ENV{USERPROFILE} : undef);
  my $base =
    $ENV{XDG_CACHE_HOME} ||
    ($^O eq 'MSWin32' ? $ENV{LOCALAPPDATA} : undef) ||
    ($home &&
      File::Spec->catdir(
        $home,
        $^O eq 'darwin' ? ('Library', 'Caches') : '.cache',
      )) ||
    return undef;
  return File::Spec->catdir($base, 'perlier');
}

sub digest ($self, $bytes) {
  return Digest::SHA::sha256($bytes);
}

# A name for perlier's code and these layout options, or undef when the
# code cannot be told apart: then there is no cache.
sub profile_id ($self, $options) {
  my $code = $self->{code} //= eval { _code_identity() } // '';
  return undef if !length $code;
  my $layout = join "\0", map { "$_=$options->{$_}" } sort keys %$options;
  return Digest::SHA::sha256_hex("$code\0$layout");
}

# The modules perl loaded, and the compiled grammar, byte for byte: a change
# without a new version counts too
sub _code_identity () {
  my @files = (
    (map { $INC{$_} } sort grep { m{\APerlier(?:/|\.pm\z)} } keys %INC),
    grep { m{/Perlier/} } @DynaLoader::dl_shared_objects,
  );
  die "Perlier is not loaded\n" if !grep { m{/Perlier/Tree\.pm\z} } @files;
  my $sha = Digest::SHA->new(256);
  $sha->add("$^V\0");
  $sha->addfile($_, 'b') for @files;
  return $sha->hexdigest;
}

sub knows ($self, $profile, $digest) {
  return !!0 if !defined $self->_entries($profile)->{$digest};
  $self->_use($profile, $digest);
  return !!1;
}

sub add ($self, $profile, $digest) {
  $self->_use($profile, $digest);
  return;
}

sub _use ($self, $profile, $digest) {
  my $entries = $self->_entries($profile);
  return if ($entries->{$digest} // -1) >= $self->{today};
  $entries->{$digest} = $self->{today};
  $self->{changed}{$profile} = 1;
  return;
}

# Writes the profiles that changed, merged with what other runs wrote
sub save ($self) {
  my @changed = sort keys %{$self->{changed} // {}};
  return if !@changed;
  my $ok = eval {
    _make_dir($self->{dir});
    for my $profile (@changed) {
      my $file = $self->_file($profile);
      my %merged = %{_read($file)};
      my $mine = $self->{entries}{$profile};
      for my $digest (keys %$mine) {
        $merged{$digest} = $mine->{$digest}
          if ($merged{$digest} // -1) < $mine->{$digest};
      }
      my $oldest = $self->{today} - $KEEP_DAYS;
      _write(
        $self->{dir},
        $file,
        join '',
          map { pack 'a32 N', $_, $merged{$_} } sort grep {
            $merged{$_} >= $oldest
          } keys %merged,
      );
    }
    $self->_forget_old_files;
    1;
  };
  warn "[warn] cache: $@" if !$ok && $self->{warn_on_failure};
  return;
}

sub _entries ($self, $profile) {
  return $self->{entries}{$profile} //= _read($self->_file($profile));
}

sub _file ($self, $profile) {
  return File::Spec->catfile($self->{dir}, "$profile.cache");
}

# Anything but a cache file of this format reads as empty
sub _read ($file) {
  return {} if !-f $file;
  open my $fh, '<:raw', $file or return {};
  my $bytes =
    do {
      local $/;
      <$fh>;
    } // return {};
  return {} if substr($bytes, 0, length $MAGIC, '') ne $MAGIC;
  return {} if length($bytes) % $RECORD;
  return { unpack '(a32 N)*', $bytes };
}

sub _write ($dir, $file, $records) {
  my $tmp =
    eval { File::Temp->new(DIR => $dir, SUFFIX => '.tmp') } //
    die "$dir: cannot write\n";
  binmode $tmp;
  print {$tmp} $MAGIC, $records;
  close $tmp or die "$file: $!\n";
  # File::Temp makes it private; a cache is as shared as its directory
  chmod 0666 & ~umask, $tmp->filename;
  rename $tmp->filename, $file or die "$file: $!\n";
  $tmp->unlink_on_destroy(0);
  return;
}

sub _make_dir ($dir) {
  return if -d $dir;
  require File::Path;
  File::Path::make_path($dir, { error => \my $errors });
  die "$dir: cannot create\n" if !-d $dir;
  # Tools that back up or archive skip directories marked as caches
  open my $tag, '>', File::Spec->catfile($dir, 'CACHEDIR.TAG') or return;
  print {$tag}
    "Signature: 8a477f597d28d172789f06886806bc55\n",
    "# perlier's cache; see https://bford.info/cachedir/\n";
  return;
}

# Profiles of older perliers and other options, unused for a month, and
# what an interrupted write left
sub _forget_old_files ($self) {
  opendir my $dh, $self->{dir} or return;
  for my $name (readdir $dh) {
    my $days =
      $name =~ /\A[0-9a-f]{64}\.cache\z/
        ? $KEEP_DAYS
        : $name =~ /\.tmp\z/
          ? 1
          : next;
    my $file = File::Spec->catfile($self->{dir}, $name);
    my $age = -M $file // next; # another run removed it
    unlink $file if $age > $days;
  }
  return;
}

1;
