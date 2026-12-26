import dream_agent/memory.{type Store}
import dream_agent/store/file_types.{type File, AnthropicListing}
import dream_agent/store/files.{type Transaction, create_file_store}
import gleam/option.{type Option}

pub fn files(
  rows: Store(services, File),
  transact: Transaction(services),
  bytes: Int,
) -> Option(Store(services, File)) {
  create_file_store(rows, transact, bytes, AnthropicListing)
}
