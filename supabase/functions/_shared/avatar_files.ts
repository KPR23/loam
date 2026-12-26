// Storage lists one level at a time and returns subfolders as entries without an ID. Removing a
// folder's name deletes nothing, so a nested upload has to be found file by file.
type ListFolder = (folder: string) => PromiseLike<{ data: { name: string; id: string | null }[] | null; error: unknown }>;

export async function avatarFiles(list: ListFolder, folder: string, limit = 100): Promise<string[]> {
  const { data, error } = await list(folder);
  if (error) throw new Error("avatar_list_failed");
  const files: string[] = [];
  for (const entry of data ?? []) {
    if (files.length >= limit) break;
    const path = `${folder}/${entry.name}`;
    if (entry.id === null) files.push(...await avatarFiles(list, path, limit - files.length));
    else files.push(path);
  }
  return files;
}
