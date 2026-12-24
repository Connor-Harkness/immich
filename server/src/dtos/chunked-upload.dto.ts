import { ApiProperty, OmitType } from '@nestjs/swagger';
import { Type } from 'class-transformer';
import { IsInt, Max, Min } from 'class-validator';
import { AssetMediaCreateDto, UploadFieldName } from 'src/dtos/asset-media.dto';

export class ChunkedUploadCompleteDto extends OmitType(AssetMediaCreateDto, [
  UploadFieldName.ASSET_DATA,
  UploadFieldName.SIDECAR_DATA,
] as const) {}

export class ChunkedUploadCreateDto {
  @ApiProperty({ description: 'Total file size in bytes' })
  @Type(() => Number)
  @IsInt()
  @Min(1)
  @Max(10 * 1024 ** 3)
  size!: number;
}

export class ChunkedUploadConfigDto {
  @ApiProperty({ description: 'Chunk size in bytes, or zero when disabled' })
  chunkSize!: number;
}

export class ChunkedUploadCreatedDto extends ChunkedUploadConfigDto {
  @ApiProperty({ description: 'Upload session ID' })
  id!: string;
}

export class ChunkedUploadOffsetDto {
  @ApiProperty({ description: 'Offset immediately after the accepted chunk' })
  offset!: number;
}
