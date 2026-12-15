import { supabase } from './supabaseClient'

export const BLOG_IMAGE_BUCKET = 'blog-images'
export const MAX_IMAGE_BYTES = 5 * 1024 * 1024
const ALLOWED_TYPES = ['image/jpeg', 'image/png', 'image/webp', 'image/gif', 'image/avif']

// Uploads an image file to a public Supabase Storage bucket and returns its
// public URL. Requires the bucket + admin policies from
// scripts/create-blog-images-bucket.sql.
export async function uploadImage(
  file: File,
  folder: string,
  bucket: string = BLOG_IMAGE_BUCKET,
): Promise<string> {
  if (!ALLOWED_TYPES.includes(file.type)) {
    throw new Error('Unsupported file type. Use JPG, PNG, WebP, GIF or AVIF.')
  }
  if (file.size > MAX_IMAGE_BYTES) {
    throw new Error('Image is too large. Maximum size is 5 MB.')
  }

  const ext = file.name.includes('.') ? file.name.split('.').pop()!.toLowerCase() : 'jpg'
  const safeFolder = folder.replace(/[^a-z0-9-_]/gi, '') || 'misc'
  const path = `${safeFolder}/${Date.now()}-${crypto.randomUUID().slice(0, 8)}.${ext}`

  const { error } = await supabase.storage
    .from(bucket)
    .upload(path, file, { contentType: file.type, cacheControl: '31536000', upsert: false })
  if (error) throw error

  return supabase.storage.from(bucket).getPublicUrl(path).data.publicUrl
}
