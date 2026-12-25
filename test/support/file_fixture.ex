defmodule PhoenixKitCustomerSupport.Test.FileFixture do
  @moduledoc """
  A stored-file row for attachment tests: the database record only, no bytes
  in any bucket.
  """

  alias PhoenixKit.Modules.Storage.File, as: StoredFile
  alias PhoenixKitCustomerSupport.Test.Repo

  def file_fixture(user, name \\ nil) do
    n = System.unique_integer([:positive])
    name = name || "file-#{n}.txt"

    Repo.insert!(%StoredFile{
      original_file_name: name,
      file_name: "stored-#{n}.txt",
      mime_type: "text/plain",
      file_type: "document",
      ext: "txt",
      file_checksum: "checksum-#{n}",
      user_file_checksum: "user-checksum-#{n}",
      size: 12,
      status: "active",
      user_uuid: user.uuid
    })
  end
end
