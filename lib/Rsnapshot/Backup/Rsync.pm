package Rsnapshot::Backup::Rsync;
use Agentic::Strict;
use Cwd qw(cwd);
use Rsnapshot::State ();
use Rsnapshot::Exit ();
use Rsnapshot::Log ();
use Rsnapshot::Display ();
use Rsnapshot::Path ();
use Rsnapshot::Command ();
use Rsnapshot::Value ();
use Rsnapshot::Backup::Rsync::Command ();
use Rsnapshot::Rotate::Dirs ();

our $VERSION = '0.01';

# The rsync half of a backup: per-backup-point options and turning the source
# into the arguments rsync will be called with.
#
# The command itself lives in Rsnapshot::Backup::Rsync::Command.

my @RSYNC_POINT_OPTIONS = (
	[
		'rsync_short_args',
		sub {
			my ( $state, $value, $a ) = @_;
			$a->{short} = $value;
		}
	],
	[
		'extra_rsync_short_args',
		sub {
			my ( $state, $value, $a ) = @_;
			$a->{short} .= '-' if ( !$a->{short} );
			$a->{short} .= substr $value, 1;
		}
	],
	[
		'rsync_long_args',
		sub {
			my ( $state, $value, $a ) = @_;
			$a->{long} = [ Rsnapshot::Command::split_long_args_with_quotes( $state,  'rsync_long_args (for a backup point)', $value ) ];
		}
	],
	[
		'extra_rsync_long_args',
		sub {
			my ( $state, $value, $a ) = @_;
			push(
				@{ $a->{long} },
				Rsnapshot::Command::split_long_args_with_quotes( $state,  'extra_rsync_long_args (for a backup point)', $value )
			);
		}
	],
	[
		'ssh_args',
		sub {
			my ( $state, $value, $a ) = @_;
			$a->{ssh} = $value;
		}
	],
	[
		'extra_ssh_args',
		sub {
			my ( $state, $value, $a ) = @_;
			$a->{ssh} .= ' ' . $value;
		}
	],
	[
		'one_fs',
		sub {
			my ( $state, $value, $a ) = @_;
			$a->{short} .= 'x' if ( 1 == $value );
		}
	],
);

sub rsync_backup_point {
	my $state = shift(@_);
	my $interval = shift(@_);
	my $bp_ref   = shift(@_);

	_rsync_check_point_args( $state, $interval, $bp_ref );

	# set up default args for rsync and ssh
	my $ssh_args         = $state->default_ssh_args;
	my $rsync_short_args = $state->default_rsync_short_args;
	my $rsync_long_args  = $state->default_rsync_long_args;

	# other misc variables
	my $src = $$bp_ref{'src'};
	my $lvm = { oldpwd => undef, lvm_src => undef };

	# if we're doing a "sync", then look at [lowest-interval].0 instead of [cur-interval].1
	my $start_num = ( $interval eq 'sync' ) ? 0 : 1;

	my ( $interval_link_dest, $interval_num_link_dest ) =
		Rsnapshot::Backup::Rsync::Command::_rsync_find_link_dest( $state,  $interval, $bp_ref, $start_num );

	# a destination that already failed is skipped (rollback plan)
	if ( Rsnapshot::Backup::Rsync::Command::_rsync_is_rolled_back( $state,  $bp_ref, $src ) ) {
		return (undef);
	}

	# config-file rsync/ssh arguments override the built-in defaults
	( $rsync_short_args, $rsync_long_args, $ssh_args ) =
		Rsnapshot::Backup::Rsync::Command::_rsync_config_args( $state,  $rsync_short_args, $rsync_long_args, $ssh_args );

	# extra verbose?
	$rsync_short_args .= 'v' if $state->verbose > 3;

	# split up rsync long args into an array, paying attention to
	# quoting - ideally we'd use Text::Balanced or similar, but that's
	# only relatively recently gone into core
	my @rsync_long_args_stack = Rsnapshot::Command::split_long_args_with_quotes( $state, 'rsync_long_args', $rsync_long_args);

	# create $interval.0/$$bp_ref{'dest'} or .sync/$$bp_ref{'dest'} directory if it doesn't exist
	# (this may create the .sync dir, which is why we had to check for it above)
	Rsnapshot::Rotate::Dirs::create_backup_point_dir( $state, $interval, $bp_ref);

	# per-backup-point options over the global rsync/ssh arguments
	_rsync_apply_point_opts( $state,  $bp_ref, \$rsync_short_args, \@rsync_long_args_stack, \$ssh_args );

	# apply the source kind rules (local, ssh, anonymous rsync, cwrsync, LVM)
	$src = _rsync_apply_source_kind( $state,  $src, $ssh_args, \$rsync_short_args, \@rsync_long_args_stack, $lvm );

	# if we're using --link-dest, we'll need to specify the link-dest directory target
	# this varies depending on whether we're operating on the lowest interval or doing a 'sync'
	_rsync_push_link_dest( $state, \@rsync_long_args_stack, $interval_link_dest, $interval_num_link_dest, $bp_ref )
		if 1 == $state->link_dest;

	Rsnapshot::Backup::Rsync::Command::_rsync_link_source_file( $state,  $bp_ref, $interval, $interval_link_dest, $interval_num_link_dest, $src );

	# put a trailing slash on the source if we know it's a directory and it doesn't have one
	if ( (-d "$src") && ($$bp_ref{'src'} !~ /\/$/) ) {
		$src .= '/';
	}

	my @cmd_stack = Rsnapshot::Backup::Rsync::Command::_rsync_assemble_command( $state, 
		$interval, $bp_ref, $src, $rsync_short_args, \@rsync_long_args_stack
	);

	my $result = Rsnapshot::Backup::Rsync::Command::_rsync_run_command( $state,  $bp_ref, \@cmd_stack );

	Rsnapshot::Backup::Rsync::Command::_rsync_lvm_cleanup( $state,  $lvm->{'lvm_src'}, $lvm->{'oldpwd'}, \$result );

	return;
}

# the four values rsync_backup_point() cannot work without
sub _rsync_check_point_args {
	my $state = shift(@_);
	my ( $interval, $bp_ref ) = @_;

	Rsnapshot::Exit::bail( $state, 'interval not defined in rsync_backup_point()') if !defined($interval);
	Rsnapshot::Exit::bail( $state, 'bp_ref not defined in rsync_backup_point()')  if !defined($bp_ref);
	Rsnapshot::Exit::bail( $state, 'src not defined in rsync_backup_point()')     if !defined($$bp_ref{'src'});
	Rsnapshot::Exit::bail( $state, 'dest not defined in rsync_backup_point()')    if !defined($$bp_ref{'dest'});

	return;
}

# --link-dest points at the previous snapshot of this backup point
sub _rsync_push_link_dest {
	my $state = shift(@_);
	my ( $long_ref, $interval_link_dest, $interval_num_link_dest, $bp_ref ) = @_;
	my $config = $state->config;

	# bp_ref{'dest'} and snapshot_root have already been validated, but these might be blank
	return unless defined($interval_link_dest) && defined($interval_num_link_dest);

	push(@$long_ref,
		"--link-dest=$config->{'snapshot_root'}/$interval_link_dest.$interval_num_link_dest/$$bp_ref{'dest'}"
	);

	return;
}

sub _rsync_apply_point_opts {
	my $state = shift(@_);
	my ( $bp_ref, $short_ref, $long_ref, $ssh_ref ) = @_;

	my $args = {
		short => $$short_ref,
		long  => $long_ref,
		ssh   => $$ssh_ref,
	};

	my $opts = $$bp_ref{'opts'};

	if ($opts) {
		for my $option (@RSYNC_POINT_OPTIONS) {
			my ( $name, $apply ) = @$option;
			next unless defined $opts->{$name};
			$apply->( $state, $opts->{$name}, $args );
		}
	}

	# one_fs from the config applies unless the backup point set its own
	my $point_set_one_fs = $opts && defined $opts->{one_fs};
	if ( !$point_set_one_fs && $state->one_fs ) {
		$args->{short} .= 'x';
	}

	$$short_ref = $args->{short};
	$$ssh_ref   = $args->{ssh};
	@$long_ref  = @{ $args->{long} };

	return;
}

sub _rsync_apply_source_kind {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $src, $ssh_args, $short_ref, $long_ref, $lvm ) = @_;

	my $rsync_short_args      = $$short_ref;
	my @rsync_long_args_stack = @$long_ref;
	my $linux_lvm_oldpwd      = $lvm->{oldpwd};
	my $lvm_src               = $lvm->{lvm_src};
	my $result                = undef;

		# SEE WHAT KIND OF SOURCE WE'RE DEALING WITH
		#
		# local filesystem
		if (Rsnapshot::Path::is_real_local_abs_path($src)) {

			# no change

			# if this is a user@host:/path (or ...:./path, or ...:~/...), use ssh
		}
		elsif (Rsnapshot::Path::is_ssh_path($src)) {

			# if we have any args for SSH, add them
			if (defined($ssh_args)) {
				push(@rsync_long_args_stack, "--rsh=$config->{'cmd_ssh'} $ssh_args");

			}

			# no arguments is the default
			else {
				push(@rsync_long_args_stack, "--rsh=$config->{'cmd_ssh'}");
			}

			# anonymous rsync
		}
		elsif (Rsnapshot::Path::is_anon_rsync_path($src)) {

			# make rsync quiet if we're running in quiet mode
			if ($state->verbose < 2) { $rsync_short_args .= 'q'; }

			# cwrsync path
		}
		elsif (Rsnapshot::Path::is_cwrsync_path($src)) {

			# make rsync quiet if we're running in quiet mode
			if ($state->verbose < 2) { $rsync_short_args .= 'q'; }

			# LVM path
		}
		elsif (Rsnapshot::Path::is_linux_lvm_path($src)) {

			# take LVM snapshot and mount, reformat src into local path
			( $lvm_src, $linux_lvm_oldpwd, $src ) = _rsync_lvm_prepare( $state, $src );

		}
		# this should have already been validated once, but better safe than sorry
		else {
			Rsnapshot::Exit::bail( $state, "Could not understand source \"$src\" in backup_lowest_interval()");
		}

	$$short_ref    = $rsync_short_args;
	@$long_ref     = @rsync_long_args_stack;
	$lvm->{oldpwd} = $linux_lvm_oldpwd;
	$lvm->{lvm_src} = $lvm_src;

	return $src;
}

# create and mount the LVM snapshot, then point src at the mount point
sub _rsync_lvm_prepare {
	my $state = shift(@_);
	my $src    = shift(@_);
	my $config = $state->config;
	my $mountpath = $config->{'linux_lvm_mountpath'};

	for my $required (qw(linux_lvm_snapshotsize linux_lvm_snapshotname linux_lvm_vgpath linux_lvm_mountpath)) {
		Rsnapshot::Exit::bail( $state, "Missing required argument for LVM source: $required")
			unless defined( $config->{$required} );
	}

	my $lvm_src = $src;

	linux_lvm_snapshot_create(linux_lvm_parseurl($lvm_src));
	$state->traps->{"linux_lvm_snapshot"} = $lvm_src;
	linux_lvm_mount(linux_lvm_parseurl($lvm_src));
	$state->traps->{"linux_lvm_mountpoint"} = 1;

	# rewrite src to point to mount path
	# - to avoid including the mountpath in the snapshot, change the working directory and use a relative source
	my $oldpwd = cwd();
	Rsnapshot::Display::print_cmd( $state, "chdir($mountpath)");
	if ( (0 == $state->test_mode) && (0 == chdir($mountpath)) ) {
		Rsnapshot::Exit::bail( $state, "Could not change directory to \"$mountpath\"");
	}

	return ( $lvm_src, $oldpwd, './' . (linux_lvm_parseurl($lvm_src))[2] );
}

1;
