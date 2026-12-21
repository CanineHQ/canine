# == Schema Information
#
# Table name: users
#
#  id                         :bigint           not null, primary key
#  admin                      :boolean          default(FALSE)
#  announcements_last_read_at :datetime
#  consumed_timestep          :integer
#  current_sign_in_at         :datetime
#  current_sign_in_ip         :string
#  email                      :string           default(""), not null
#  encrypted_password         :string           default(""), not null
#  first_name                 :string
#  invitation_accepted_at     :datetime
#  invitation_created_at      :datetime
#  invitation_limit           :integer
#  invitation_sent_at         :datetime
#  invitation_token           :string
#  invitations_count          :integer          default(0)
#  invited_by_type            :string
#  last_name                  :string
#  last_sign_in_at            :datetime
#  last_sign_in_ip            :string
#  otp_backup_codes           :string           is an Array
#  otp_required_for_login     :boolean
#  otp_secret                 :string
#  password_change_required   :boolean          default(FALSE)
#  remember_created_at        :datetime
#  reset_password_sent_at     :datetime
#  reset_password_token       :string
#  sign_in_count              :integer          default(0), not null
#  created_at                 :datetime         not null
#  updated_at                 :datetime         not null
#  default_account_id         :bigint
#  invited_by_id              :bigint
#
# Indexes
#
#  index_users_on_default_account_id    (default_account_id)
#  index_users_on_email                 (email) UNIQUE
#  index_users_on_invitation_token      (invitation_token) UNIQUE
#  index_users_on_invited_by            (invited_by_type,invited_by_id)
#  index_users_on_invited_by_id         (invited_by_id)
#  index_users_on_reset_password_token  (reset_password_token) UNIQUE
#
# Foreign Keys
#
#  fk_rails_...  (default_account_id => accounts.id) ON DELETE => nullify
#
class User < ApplicationRecord
  # Include default devise modules. Others available are:
  # :confirmable, :lockable, :timeoutable, :recoverable
  devise :invitable, :database_authenticatable,
         :registerable, :rememberable, :validatable, :trackable, :omniauthable

  validates :password, password_complexity: true, if: :password_required?

  has_one_attached :avatar
  has_person_name

  before_save :downcase_email

  belongs_to :default_account, class_name: "Account", optional: true
  has_many :account_users, dependent: :destroy
  has_many :accounts, through: :account_users, dependent: :destroy
  has_many :owned_accounts, class_name: "Account", foreign_key: "owner_id", dependent: :destroy
  has_many :team_memberships, dependent: :destroy
  has_many :teams, through: :team_memberships

  has_many :providers, dependent: :destroy
  has_many :clusters, through: :accounts
  has_many :build_clouds, through: :clusters
  has_many :projects, through: :accounts
  has_many :add_ons, through: :accounts
  has_many :agent_computers, through: :accounts
  has_many :account_teams, through: :accounts, source: :teams
  has_many :services, through: :accounts
  has_many :api_tokens, dependent: :destroy
  has_many :shell_tokens, dependent: :destroy
  has_many :favorites, dependent: :destroy
  has_one :email_preference, dependent: :destroy

  validate :default_account_must_be_accessible, if: -> { default_account_id.present? && default_account_id_changed? }

  def preferred_account
    accounts.find_by(id: default_account_id) || accounts.order(:id).first
  end

  def email_enabled?(type)
    email_preference&.public_send(:"#{type}?") != false
  end

  # Doorkeeper
  has_many :access_grants,
            class_name: 'Doorkeeper::AccessGrant',
            foreign_key: :resource_owner_id,
            dependent: :delete_all # or :destroy if you need callbacks

  has_many :access_tokens,
            class_name: 'Doorkeeper::AccessToken',
            foreign_key: :resource_owner_id,
            dependent: :delete_all # or :destroy if you need callbacks

  attr_readonly :admin

  def self.ransackable_attributes(auth_object = nil)
    %w[email first_name last_name created_at]
  end

  # has_many :notifications, as: :recipient, dependent: :destroy, class_name: "Noticed::Notification"
  # has_many :notification_mentions, as: :record, dependent: :destroy, class_name: "Noticed::Event"

  def omniauth_user?
    providers.where(provider: Devise.omniauth_configs.keys.map(&:to_s)).where.not(uid: nil).exists?
  end

  def github_provider
    providers.find_by(provider: "github")
  end

  def stack_manager_access_token(stack_manager)
    return nil unless stack_manager
    provider_name = stack_manager.provider_name
    return nil unless provider_name
    providers.find_by(provider: provider_name)&.access_token
  end

  def portainer_access_token
    return @portainer_access_token if @portainer_access_token
    @portainer_access_token = providers.find_by(provider: "portainer")&.access_token
  end

  # Two-factor authentication (ROTP)
  def self.generate_otp_secret
    ROTP::Base32.random
  end

  def validate_and_consume_otp!(code)
    return false unless code.present? && otp_secret.present?

    totp = ROTP::TOTP.new(otp_secret)
    totp.verify(code.gsub(/\s+/, ""), drift_behind: 90, drift_ahead: 90).present?
  end

  def invalidate_otp_backup_code!(code)
    return false unless code.present? && otp_backup_codes.present?

    codes = otp_backup_codes.dup
    if codes.delete(code.strip)
      update!(otp_backup_codes: codes)
      true
    else
      false
    end
  end

  def generate_otp_backup_codes!
    codes = Array.new(12) { SecureRandom.hex(4) }
    update!(otp_backup_codes: codes)
    codes
  end

  def two_factor_qr_code_svg
    totp = ROTP::TOTP.new(otp_secret, issuer: "Canine")
    uri = totp.provisioning_uri(email)
    qrcode = RQRCode::QRCode.new(uri)
    qrcode.as_svg(module_size: 5, standalone: true, use_path: false, fill: "fff", color: "000", shape_rendering: "crispEdges")
  end

  def needs_stack_manager_credential?(account)
    sm = account.stack_manager
    sm.present? &&
      sm.enable_role_based_access_control? &&
      stack_manager_access_token(sm).blank?
  end

  private

  def downcase_email
    self.email = email.downcase
  end

  def default_account_must_be_accessible
    return if account_users.exists?(account_id: default_account_id)

    errors.add(:default_account, "must be an organization you belong to")
  end
end
