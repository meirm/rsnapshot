package Rsnapshot::Config::Directives::Backups;
use Agentic::Strict;
use Rsnapshot::State ();
use Rsnapshot::Config::Error ();
use Rsnapshot::Config::Options ();
use Rsnapshot::Value ();
use Rsnapshot::Path ();
use Rsnapshot::Config::Commands ();

our $VERSION = '0.01';

# the LVM directives a "backup vg/lv/..." point needs before it can work
my @BACKUP_LVM_REQUIRED = qw(
	linux_lvm_cmd_lvcreate
	linux_lvm_cmd_lvremove
	linux_lvm_cmd_mount
	linux_lvm_cmd_umount
	linux_lvm_snapshotsize
	linux_lvm_snapshotname
	linux_lvm_vgpath
	linux_lvm_mountpath
);

sub _cfg_directive_backup {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $var, $value, $value2, $value3, $line, $file_line_num ) = @_;

	my $src     = $value;     # source directory
	my $dest    = $value2;    # dest directory
	my $opt_str = $value3;    # option string from this backup point

	return 0 unless _backup_guards_ok( $state, $src, $dest, $line, $file_line_num );
	return 0 unless _backup_source_ok( $state, $src, $line, $file_line_num );

	return 0 unless _backup_dest_ok( $state, $dest, $line, $file_line_num );

	my $opts_ref;
	if ( defined($opt_str) && $opt_str ) {
		$opts_ref = Rsnapshot::Config::Options::parse_backup_opts( $state, $opt_str );
		if ( !defined($opts_ref) ) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num,
				"$line - Syntax error on line $file_line_num in extra opts: $opt_str" );
			return 0;
		}
	}
	push( @{ $state->backup_points }, _backup_point_record( $state, $src, $dest, $opts_ref ) );

	return 1;
}

# the checks that must pass before a backup point can be validated further
# the destination of a backup point is a local relative path
sub _backup_dest_ok {
	my ( $state, $dest, $line, $file_line_num ) = @_;

	return 1 if Rsnapshot::Path::is_valid_local_non_abs_path($dest);

	Rsnapshot::Config::Error::config_err( $state, $file_line_num,
		"$line - Backup destination $dest must be a local, relative path" );
	return 0;
}

sub _backup_guards_ok {
	my ( $state, $src, $dest, $line, $file_line_num ) = @_;

	return 0 unless _backup_fields_ok( $state, $src, $dest, $line, $file_line_num );

	if ( Rsnapshot::Path::is_directory_traversal($src) ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - Directory traversal attempted in $src" );
		return 0;
	}

	if ( Rsnapshot::Path::is_directory_traversal($dest) ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - Directory traversal attempted in $dest" );
		return 0;
	}

	return 1;
}

# snapshot_root must be set first, and both fields must be present
sub _backup_fields_ok {
	my ( $state, $src, $dest, $line, $file_line_num ) = @_;

	if ( !defined( $state->config->{'snapshot_root'} ) ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - snapshot_root needs to be defined before backup points" );
		return 0;
	}

	if ( !defined($src) ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - no source path specified for backup point" );
		return 0;
	}

	if ( !defined($dest) || $dest eq "" ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - no destination path specified for backup point" );
		return 0;
	}

	return 1;
}

# is this source usable given what the config declares?
sub _backup_source_ok {
	my ( $state, $src, $line, $file_line_num ) = @_;

	return 1
		if Rsnapshot::Path::is_real_local_abs_path($src)
			|| Rsnapshot::Path::is_anon_rsync_path($src)
			|| Rsnapshot::Path::is_cwrsync_path($src);

	return _backup_ssh_ok( $state, $src, $line, $file_line_num )
		if Rsnapshot::Path::is_ssh_path($src);

	return _backup_lvm_ok( $state, $src, $line, $file_line_num )
		if Rsnapshot::Path::is_linux_lvm_path($src);

	Rsnapshot::Config::Error::config_err( $state, $file_line_num,
		"$line - Source directory \"$src\" doesn't exist" );
	return 0;
}

# ssh sources need cmd_ssh; lvm sources need the whole lvm directive set
sub _backup_ssh_ok {
	my ( $state, $src, $line, $file_line_num ) = @_;

	return 1 if defined $state->config->{'cmd_ssh'};

	Rsnapshot::Config::Error::config_err( $state, $file_line_num,
		"$line - Cannot handle $src, cmd_ssh not defined in " . $state->config_file );
	return 0;
}

sub _backup_lvm_ok {
	my ( $state, $src, $line, $file_line_num ) = @_;

	for my $directive (@BACKUP_LVM_REQUIRED) {
		next if defined $state->config->{$directive};
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - Cannot handle $src, $directive not defined in " . $state->config_file );
		return 0;
	}

	return 1;
}

sub _backup_point_record {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $src, $dest, $opts_ref ) = @_;

	my %hash = (
		src  => $src,
		dest => Rsnapshot::Path::normalize_dest_file_path_part($dest),
	);

	$hash{'opts'} = $opts_ref if defined $opts_ref;

	# If this backup point contains the snapshot root, exclude the snapshot
	# root from it (anchored by the leading slash of snapshot_root, "/" modifier
	# so it only matches the snapshot root, regardless of --relative).
	if ( Rsnapshot::Path::is_real_local_abs_path("$src") && ( $config->{'snapshot_root'} =~ m/^$src/ ) ) {
		$hash{'opts'}{'extra_rsync_long_args'} .= sprintf( ' --filter=-/_%s', $config->{'snapshot_root'} );
	}

	return \%hash;
}

sub _cfg_directive_backup_script {
	my $state = shift(@_);
	my $config = $state->config;
	my ( $var, $value, $value2, $value3, $line, $file_line_num ) = @_;

	my $full_script = $value;     # backup script to run (including args)
	my $dest        = $value2;    # dest directory

	return 0 unless _backup_script_guards_ok( $state, $dest, $line, $file_line_num );

	my $script = ( split( /\s+/, $full_script ) )[0];

	return 0 unless _backup_script_dest_ok( $state, $dest, $line, $file_line_num );
	return 0 unless _backup_script_file_ok( $state, $script, $line, $file_line_num );

	push( @{ $state->backup_points },
		{
			script => $full_script,
			dest   => Rsnapshot::Path::normalize_dest_file_path_part($dest),
		} );

	return 1;
}

# destination of a backup_script: a relative path, no directory traversal
# snapshot_root must be set first, and the destination must be given
sub _backup_script_guards_ok {
	my ( $state, $dest, $line, $file_line_num ) = @_;

	if ( !defined( $state->config->{'snapshot_root'} ) ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - snapshot_root needs to be defined before backup scripts" );
		return 0;
	}

	if ( !defined($dest) ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - no destination path specified" );
		return 0;
	}

	return 1;
}

sub _backup_script_dest_ok {
	my ( $state, $dest, $line, $file_line_num ) = @_;

	if ( 0 == Rsnapshot::Path::is_valid_local_non_abs_path($dest) ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - Backup destination $dest must be a local, relative path" );
		return 0;
	}

	if ( 1 == Rsnapshot::Path::is_directory_traversal($dest) ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - Directory traversal attempted in $dest" );
		return 0;
	}

	return 1;
}

# the script must exist, be executable and be an absolute path
sub _backup_script_file_ok {
	my ( $state, $script, $line, $file_line_num ) = @_;

	if ( ( !-f "$script" ) || ( !-x "$script" ) || !Rsnapshot::Path::is_real_local_abs_path($script) ) {
		Rsnapshot::Config::Error::config_err( $state, $file_line_num,
			"$line - \"$script\" is not executable or can't be found."
				. ( $script !~ m{^/} ? ' Please use an absolute path.' : '' ) );
		return 0;
	}

	return 1;
}

sub _cfg_directive_backup_exec {
	my $state = shift(@_);
	my ($var, $value, $value2, $value3, $line, $file_line_num) = @_;
	my $line_syntax_ok = 0;

		my %hash;
		my $cmd = $value;
		my $importance = $value2;
		if (!defined($cmd)) {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - a command to be executed must be provided");
		return $line_syntax_ok;
		}

		# Valid importance level options: 'optional', 'required'.
		# Default value if not specified: 'optional'
		if (!defined($importance)) {
			$importance = 'optional';
		}
		elsif ($importance ne 'optional' && $importance ne 'required') {
			Rsnapshot::Config::Error::config_err( $state, $file_line_num, "$line - requirement level \"$importance\" is invalid");
		return $line_syntax_ok;
		}
		$hash{'cmd'}        = $cmd;
		$hash{'importance'} = $importance;
		$line_syntax_ok = 1;
		push( @{ $state->backup_points }, \%hash);
		return $line_syntax_ok;

	return $line_syntax_ok;
}

# include_file / exclude_file: the path must be an absolute, readable file

# "--include-from=$value" / "--exclude-from=$value" accumulates on the state

1;
